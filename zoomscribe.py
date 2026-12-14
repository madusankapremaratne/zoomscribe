#!/usr/bin/env python3
"""zoomscribe: record Zoom audio on macOS and transcribe it locally.

Commands:
  devices      list audio input devices that ffmpeg can see
  test         record 5 seconds and report whether sound is arriving
  record       record the chosen device until Ctrl-C, in 5 minute segments
  transcribe   transcribe a recorded session with a local Whisper model

Audio and text stay on this machine. Tell everyone on the call that you record.
"""
import argparse
import datetime
import inspect
import os
import re
import shutil
import subprocess
import sys
import wave
from dataclasses import dataclass, field
from pathlib import Path

HOME_DIR = Path(os.environ.get("ZOOMSCRIBE_HOME", Path.home() / "ZoomScribe"))
HERE = Path(__file__).resolve().parent
DEFAULT_DEVICE = "BlackHole"
LOW_WORD_PROB = 0.5
LOW_SEGMENT_LOGPROB = -1.0


# ---------------------------------------------------------------- helpers

def need(tool):
    path = shutil.which(tool)
    if not path:
        sys.exit(f"'{tool}' not found. Run setup.sh first (it installs ffmpeg).")
    return path


def parse_audio_devices(ffmpeg_stderr):
    """Return [(index, name)] of audio devices from `ffmpeg -list_devices` output."""
    devices, section = [], None
    for line in ffmpeg_stderr.splitlines():
        if "AVFoundation audio devices" in line:
            section = "audio"
            continue
        if "AVFoundation video devices" in line:
            section = "video"
            continue
        match = re.search(r"\[(\d+)\]\s+(.+)$", line)
        if section == "audio" and match:
            devices.append((int(match.group(1)), match.group(2).strip()))
    return devices


def list_devices():
    ffmpeg = need("ffmpeg")
    run = subprocess.run(
        [ffmpeg, "-hide_banner", "-f", "avfoundation", "-list_devices", "true", "-i", ""],
        capture_output=True, text=True)
    return parse_audio_devices(run.stderr)


def resolve_device(name_part):
    devices = list_devices()
    for index, name in devices:
        if name_part.lower() in name.lower():
            return index, name
    listing = "\n".join(f"  [{i}] {n}" for i, n in devices) or "  (none found)"
    sys.exit(f"No audio device matching '{name_part}'. Devices:\n{listing}\n"
             "Install BlackHole (setup.sh) or pass --device with part of a name above.")


def load_vocab(path):
    if not path or not Path(path).exists():
        return []
    words = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            words.append(line)
    return words


def load_corrections(path):
    """tab separated 'wrong<TAB>right' lines; '#' starts a comment."""
    pairs = []
    if not path or not Path(path).exists():
        return pairs
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "\t" not in line:
            continue
        wrong, right = line.split("\t", 1)
        pairs.append((wrong.strip(), right.strip()))
    return pairs


def apply_corrections(text, pairs):
    for wrong, right in pairs:
        text = re.sub(rf"(?<!\w){re.escape(wrong)}(?!\w)", right, text, flags=re.IGNORECASE)
    return text


# ---------------------------------------------------------------- rendering

@dataclass
class Segment:
    start: float
    end: float
    text: str
    words: list = field(default_factory=list)   # [(word, probability)]
    avg_logprob: float = 0.0
    no_speech_prob: float = 0.0


def stamp(seconds, srt=False):
    millis = int(round(seconds * 1000))
    h, rem = divmod(millis, 3_600_000)
    m, rem = divmod(rem, 60_000)
    s, ms = divmod(rem, 1000)
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}" if srt else f"{h:02d}:{m:02d}:{s:02d}"


def segment_text(seg, threshold=LOW_WORD_PROB):
    """Text of a segment, with '[?]' after words the model was unsure about."""
    if not seg.words:
        return seg.text.strip()
    parts = []
    for word, prob in seg.words:
        parts.append(word + ("[?]" if prob < threshold and word.strip() else ""))
    return "".join(parts).strip()


def needs_review(seg, threshold=LOW_WORD_PROB):
    unsure = any(p < threshold for _, p in seg.words if _.strip())
    return unsure or seg.avg_logprob < LOW_SEGMENT_LOGPROB


def render_markdown(segments, corrections=(), title="Call transcript", meta=""):
    lines = [f"# {title}", ""]
    if meta:
        lines += [meta, ""]
    lines += ["`[?]` after a word means the model was unsure of it. "
              "Check those against the audio.", "", "## Transcript", ""]
    for seg in segments:
        lines.append(f"**[{stamp(seg.start)}]** {apply_corrections(segment_text(seg), corrections)}")
        lines.append("")
    review = [s for s in segments if needs_review(s)]
    lines += ["## Needs review", ""]
    if review:
        for seg in review:
            lines.append(f"- [{stamp(seg.start)}] {apply_corrections(segment_text(seg), corrections)}")
    else:
        lines.append("Nothing flagged.")
    return "\n".join(lines).rstrip() + "\n"


def render_srt(segments, corrections=()):
    out = []
    for n, seg in enumerate(segments, 1):
        out += [str(n), f"{stamp(seg.start, True)} --> {stamp(seg.end, True)}",
                apply_corrections(seg.text.strip(), corrections), ""]
    return "\n".join(out)


# ---------------------------------------------------------------- commands

def cmd_devices(_args):
    for index, name in list_devices():
        print(f"[{index}] {name}")


def cmd_test(args):
    ffmpeg = need("ffmpeg")
    index, name = resolve_device(args.device)
    print(f"Listening to '{name}' for 5 seconds. Play something in Zoom now.")
    run = subprocess.run(
        [ffmpeg, "-hide_banner", "-f", "avfoundation", "-i", f":{index}", "-t", "5",
         "-af", "volumedetect", "-f", "null", "-"],
        capture_output=True, text=True)
    match = re.search(r"max_volume:\s*(-?[\d.]+|-inf) dB", run.stderr)
    if not match or match.group(1) == "-inf" or float(match.group(1)) < -50:
        sys.exit("No usable sound. Check that Zoom's speaker is the Multi-Output Device "
                 "and that macOS gave Terminal microphone access.")
    print(f"Sound is arriving (peak {match.group(1)} dB). Ready to record.")


def cmd_record(args):
    ffmpeg = need("ffmpeg")
    index, name = resolve_device(args.device)
    session = HOME_DIR / "sessions" / (args.name or datetime.datetime.now().strftime("%Y%m%d-%H%M"))
    session.mkdir(parents=True, exist_ok=False)
    command = [ffmpeg, "-hide_banner", "-loglevel", "warning",
               "-f", "avfoundation", "-i", f":{index}",
               "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
               "-f", "segment", "-segment_time", str(args.segment_seconds),
               "-reset_timestamps", "1", str(session / "seg_%03d.wav")]
    print(f"Recording '{name}' to {session}\nPress Ctrl-C to stop.")
    proc = subprocess.Popen(command, stdin=subprocess.PIPE)
    try:
        proc.wait()
    except KeyboardInterrupt:
        try:
            proc.stdin.write(b"q")
            proc.stdin.flush()
        except (BrokenPipeError, OSError):
            pass
        proc.wait(timeout=20)
    print(f"Saved. Transcribe with:\n  python3 zoomscribe.py transcribe {session}")


def wav_seconds(path):
    with wave.open(str(path), "rb") as handle:
        return handle.getnframes() / float(handle.getframerate())


def cmd_transcribe(args):
    try:
        from faster_whisper import WhisperModel
    except ImportError:
        sys.exit("faster-whisper is not installed. Activate the virtual environment "
                 "created by setup.sh, or run: pip install faster-whisper")
    target = Path(args.session).expanduser()
    files = sorted(target.glob("seg_*.wav")) if target.is_dir() else [target]
    if not files:
        sys.exit(f"No seg_*.wav files in {target}")
    vocab = load_vocab(args.vocab)
    corrections = load_corrections(args.corrections)
    prompt = ("Meeting about norms, agents and security. Names and terms: "
              + ", ".join(vocab) + ".") if vocab else None
    model = WhisperModel(args.model, device="auto", compute_type=args.compute_type)
    options = dict(language=args.language, initial_prompt=prompt, vad_filter=True,
                   beam_size=5, word_timestamps=True, condition_on_previous_text=False)
    if vocab and "hotwords" in inspect.signature(model.transcribe).parameters:
        options["hotwords"] = " ".join(vocab)
    segments, offset = [], 0.0
    for path in files:
        print(f"Transcribing {path.name} ...", file=sys.stderr)
        result, _info = model.transcribe(str(path), **options)
        for seg in result:
            segments.append(Segment(
                start=seg.start + offset, end=seg.end + offset, text=seg.text,
                words=[(w.word, w.probability) for w in (seg.words or [])],
                avg_logprob=seg.avg_logprob, no_speech_prob=seg.no_speech_prob))
        offset += wav_seconds(path)
    out_dir = target if target.is_dir() else target.parent
    meta = f"Model: {args.model}. Transcribed {datetime.datetime.now():%Y-%m-%d %H:%M}."
    (out_dir / "transcript.md").write_text(
        render_markdown(segments, corrections, meta=meta), encoding="utf-8")
    (out_dir / "transcript.srt").write_text(render_srt(segments, corrections), encoding="utf-8")
    print(f"Wrote {out_dir / 'transcript.md'} and transcript.srt")


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("devices").set_defaults(func=cmd_devices)
    for name, func in (("test", cmd_test), ("record", cmd_record)):
        p = sub.add_parser(name)
        p.add_argument("--device", default=DEFAULT_DEVICE, help="part of the device name")
        if name == "record":
            p.add_argument("--name", help="session folder name (default: date and time)")
            p.add_argument("--segment-seconds", type=int, default=300)
        p.set_defaults(func=func)
    p = sub.add_parser("transcribe")
    p.add_argument("session", help="a session folder or one .wav file")
    p.add_argument("--model", default="small.en",
                   help="small.en is quick; use large-v3 for a careful final pass")
    p.add_argument("--language", default="en")
    p.add_argument("--compute-type", default="int8")
    p.add_argument("--vocab", default=str(HERE / "vocabulary.txt"))
    p.add_argument("--corrections", default=str(HERE / "corrections.tsv"))
    p.set_defaults(func=cmd_transcribe)
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
