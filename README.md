# zoomscribe

Records the audio of a Zoom call on your Mac and transcribes it locally with Whisper. Nothing leaves
your machine.

There are two ways to use it. Both write to the same `~/ZoomScribe/sessions/` folders, so either can
transcribe the other's recordings.

| | Mac app ([`app/`](app/README.md)) | Command-line tool (`zoomscribe.py`) |
|---|---|---|
| Captures Zoom | Directly, no audio setup | Through BlackHole and a Multi-Output Device |
| Your microphone | Recorded as a separate track, labelled **Me** | Not recorded |
| Transcription | On-device with WhisperKit (Core ML) | faster-whisper on the CPU |
| Review | Viewer with playback, search, edits, corrections | `transcript.md` with `[?]` marks |
| Requires | macOS 14.4+ on Apple Silicon | macOS, Python 3, Homebrew |

## Mac app

    cd app
    scripts/build-app.sh
    open build/ZoomScribe.app

On first launch a short walkthrough checks the two permissions (System Audio Recording for Zoom,
Microphone for you) and downloads the speech model (about 500 MB, once).

Then ZoomScribe lives in the menu bar:

- When a Zoom call starts you get a notification with a **Record** button. It never records
  without a click. Or press **⌃⌥⌘R** anywhere.
- When you stop, the call is transcribed on your Mac. A 30 second clip takes about 2 seconds.
- **Open ZoomScribe** shows every recording. Play the call, jump between words the model was
  unsure of, fix lines, and turn a fix into a rule for future transcripts.

Details, settings and file layout: [app/README.md](app/README.md). Signing and releasing a DMG:
[app/RELEASING.md](app/RELEASING.md).

## Command-line tool

### 1. Install (once)

    ./setup.sh

This installs ffmpeg, the BlackHole 2ch virtual audio device, and faster-whisper in a local
virtual environment. BlackHole may need a restart of macOS before it appears.

### 2. Route Zoom's audio (once)

1. Open Audio MIDI Setup. Click + and choose Create Multi-Output Device.
2. Tick your speakers or headphones first, then BlackHole 2ch. Tick Drift Correction on BlackHole.
3. In Zoom, Settings, Audio, set Speaker to this Multi-Output Device.

You keep hearing the call, and BlackHole receives a copy.

Give Terminal microphone permission: System Settings, Privacy and Security, Microphone.

### 3. Use

    PY=.venv/bin/python
    $PY zoomscribe.py devices      # confirm BlackHole is listed
    $PY zoomscribe.py test         # play something in Zoom first; shows whether audio arrives
    $PY zoomscribe.py record       # start before or during the call; Ctrl-C to stop
    $PY zoomscribe.py transcribe   # transcribes the latest session

Output goes to `~/ZoomScribe/sessions/<YYYYMMDD-HHMM>/`: `transcript.md` and `transcript.srt`.
Recording is split into 5-minute WAV segments, so a crash loses little.

## Vocabulary and corrections

The app keeps these in `~/ZoomScribe/` and edits them in Settings. The command-line tool reads the
copies in this folder (or the files given with `--vocab` and `--corrections`).

- `vocabulary.txt` lists names and terms Whisper tends to mishear. They are given to Whisper before
  it transcribes. Add your own.
- `corrections.tsv` maps known mishearings to the right word (tab separated). It is applied after
  transcription.
- Words Whisper was unsure about are highlighted in the app, and marked `[?]` in `transcript.md`
  and listed under "Needs review".
- For a careful second pass use the large model: **Transcribe Carefully** in the app, or
  `transcribe --model large-v3` on the command line. It is slower and much better with accents.

## Limits

- Speakers are not identified. The app separates **Me** from **Others**, but not one participant
  from another.
- Tell every participant the call is being recorded before you start. Some participants and
  institutions require consent.
- Tested so far: unit tests for both tools, and recording and transcribing audio played in a
  browser. Not yet tested: a real Zoom call, and a notarized release of the app.
