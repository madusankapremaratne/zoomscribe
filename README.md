# zoomscribe

Records the audio of a Zoom call on your Mac and transcribes it locally with Whisper. Nothing leaves your machine.

There are two ways to use it:

- **The Mac app** in [`app/`](app/README.md): a menu bar app that records Zoom directly (no BlackHole,
  no audio setup), records your microphone too, transcribes on-device with WhisperKit, and has a
  transcript viewer for playback, search and corrections. Build with `app/scripts/build-app.sh`.
- **The command-line tool** below (`zoomscribe.py`), which uses BlackHole and faster-whisper.
  Both use the same `~/ZoomScribe/sessions/` folders, so either can transcribe the other's recordings.

## 1. Install (once)

    ./setup.sh

This installs ffmpeg, the BlackHole 2ch virtual audio device, and faster-whisper in a local virtual environment. BlackHole may need a restart of macOS before it appears.

## 2. Route Zoom's audio (once)

1. Open Audio MIDI Setup. Click + and choose Create Multi-Output Device.
2. Tick your speakers or headphones first, then BlackHole 2ch. Tick Drift Correction on BlackHole.
3. In Zoom, Settings, Audio, set Speaker to this Multi-Output Device.

You keep hearing the call, and BlackHole receives a copy.

Give Terminal microphone permission: System Settings, Privacy and Security, Microphone.

## 3. Use

    PY=.venv/bin/python
    $PY zoomscribe.py devices      # confirm BlackHole is listed
    $PY zoomscribe.py test         # play something in Zoom first; shows whether audio arrives
    $PY zoomscribe.py record       # start before or during the call; Ctrl-C to stop
    $PY zoomscribe.py transcribe   # transcribes the latest session

Output goes to `~/ZoomScribe/<session>/`: `transcript.md` and `transcript.srt`. Recording is split into 5-minute WAV segments, so a crash loses little.

## 4. Pronunciation problems

- `vocabulary.txt` lists names and terms Whisper tends to mishear. They are fed to Whisper as a prompt and as hotwords. Add your own.
- `corrections.tsv` maps known mishearings to the right word (tab separated). It is applied after transcription.
- Words Whisper was unsure about are marked `[?]` in `transcript.md`, and listed under "Needs review".
- For a careful second pass: `transcribe --model large-v3` (slower, much better on accents).

## Limits

- No speaker labels. Whisper does not identify who is talking.
- Only what Zoom plays is captured, so your own voice is missing unless you build an aggregate device that includes your microphone.
- Tell every participant the call is being recorded before you start. Some participants and institutions require consent.
- Unit tests pass (parsing, corrections, rendering). Capture and transcription were not run end to end on a Mac before delivery, so run `test` first and expect small fixes.
