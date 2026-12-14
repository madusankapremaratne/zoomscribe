# ZoomScribe for Mac

Menu bar app that records a Zoom call, both sides, without BlackHole or any audio setup.
Everything stays on this Mac. See [../docs/MAC_APP_PLAN.md](../docs/MAC_APP_PLAN.md) for the plan.

Requires macOS 14.4 or later on Apple Silicon.

## Build and run

    cd app
    scripts/build-app.sh            # builds build/ZoomScribe.app (ad hoc signed)
    open build/ZoomScribe.app

    swift test                      # unit tests

The first recording asks for two permissions:
- **Microphone**, for your side of the call.
- **System Audio Recording**, for Zoom's audio. If the "Others" meter stays empty while Zoom
  is playing, allow ZoomScribe under System Settings, Privacy & Security,
  Screen & System Audio Recording.

With ad hoc signing macOS may ask again after a rebuild, because permissions are tied to the
app's signature. Sign with `SIGN_IDENTITY="Developer ID Application: ..."` to avoid that.

## What it does (M1)

- Menu bar icon; the panel shows Start/Stop, elapsed time and level meters for "Others" (Zoom)
  and "Me" (microphone).
- Detects a Zoom call (Zoom keeps an audio output stream running during a meeting) and posts a
  notification with a **Record** button. Never records without a click. Posts a reminder when the
  call seems to have ended while still recording.
- Consent reminder before recording, with a message you can paste into the Zoom chat.
- Global shortcut **⌃⌥⌘R** starts and stops recording.
- Writes `~/ZoomScribe/sessions/<YYYYMMDD-HHMM>/`:
  - `seg_NNN.wav`: Zoom's audio, 16 kHz mono, 5-minute segments (the layout `zoomscribe.py` reads)
  - `mic/seg_NNN.wav`: your microphone, same format, aligned to the same timeline
  - `session.json`: metadata and state
- Both tracks follow the wall clock: silence is written while Zoom is quiet or the tap is being
  rebuilt (Zoom restart, output device change), so the tracks stay aligned.
- After a crash or force quit, the next launch repairs the WAV headers of the unfinished session
  and marks it `interrupted`.

## Transcription (M2)

- When a recording stops, it is transcribed on this Mac with WhisperKit (Core ML). Each track is
  transcribed separately and merged into one timeline labelled **Me** and **Others**. "Me" lines
  that repeat what "Others" said at the same moment (speaker echo picked up by the microphone)
  are dropped. Silent segments are skipped, so Whisper does not invent text for silence.
- Models download on first use into `~/Library/Application Support/ZoomScribe/Models`:
  **Quick** (small.en, about 500 MB, the default) and **Careful** (large-v3 turbo, about 1.6 GB),
  available from each recording's ••• menu.
- Speed on Apple Silicon: a 30 s clip took 1.8 s with the quick model (faster-whisper on CPU: 13 s).
  The first use downloads and compiles the model, about 2 minutes.
- Output in the session folder: `transcript.json` (segments, words, confidence, edits),
  `transcript.md`, `transcript.srt`, `transcript.txt`.
- `~/ZoomScribe/vocabulary.txt` and `corrections.tsv` work as in zoomscribe.py, with one fix:
  corrections now match the words even when Whisper was unsure of them.
- Command line, same code as the app:

      swift run -c release zscli transcribe ~/ZoomScribe/sessions/<id> [--careful] [--topic "Weekly sync"]

## Transcript viewer (M3)

- **Open ZoomScribe** in the menu (or click a recording) opens the main window: every recording
  on the left, searchable by title and transcript text, with a snippet of each match.
- The transcript screen plays the call (both tracks mixed). Click a timestamp to play from there;
  with **Follow** on, the line being spoken is selected as it plays.
- Words the model was unsure of are highlighted. The review bar counts lines that need review;
  **Previous / Next** (⌥⌘↑ / ⌥⌘↓) jump to each one and play it.
- Double-click a line to edit it. Edits are saved in `transcript.json` and the .md/.srt/.txt files
  are re-rendered; an edited line counts as reviewed. **Revert** restores the model's text.
- **Add Correction…** on a line turns a fix into a `corrections.tsv` rule, applied to this and
  every future transcript.
- **Transcribe → Transcribe Carefully** re-runs a recording with the large model.

## Settings and onboarding (M4)

- First launch opens a short walkthrough: what the app does and the consent reminder, permissions,
  speech model download, and how to start recording.
- **Permissions** (onboarding and Settings): **Check** plays a short sound and taps ZoomScribe's own
  output, which makes macOS ask for System Audio Recording and shows whether it works, without
  needing a Zoom call. Microphone has a live level test.
- **Settings** (menu, Settings…):
  - General: record microphone, consent reminder, call notifications, file split length,
    recordings folder (the app relaunches to use it), keep audio forever / 90 / 30 / 7 days
    (only for transcribed recordings; transcripts are kept), open at login, shortcut.
  - Transcription: transcribe automatically, model, language (non-English switches to the careful
    model, since the quick one is English-only), usual topic, download or delete models.
  - Vocabulary and Corrections: table editors for `vocabulary.txt` and `corrections.tsv`.

## Packaging and release (M5)

- `scripts/build-app.sh` embeds and signs Sparkle, adds the app icon (`scripts/make-icon.swift`
  draws it), and takes `VERSION`, `BUILD`, `SIGN_IDENTITY`, `SPARKLE_FEED_URL`, `SPARKLE_PUBLIC_KEY`.
- `scripts/release.sh` builds with a Developer ID, notarizes and staples the app, and produces a
  signed, notarized `build/ZoomScribe-<version>.dmg`. One-time setup and steps: [RELEASING.md](RELEASING.md).
- In-app updates (Sparkle) appear only in builds that have a feed URL and public key.
- CI (`.github/workflows/ci.yml`) runs the Python CLI tests, the Swift tests, and an ad hoc app build.

## Known issues

- SwiftPM looks for dependency resource bundles next to the `.app` folder, not inside it.
  swift-transformers only reads its bundle as a fallback when a tokenizer has no config; Whisper
  tokenizers have one, so it is not hit. See RELEASING.md.
- No notarized build has been made yet: that needs a Developer ID certificate.

## Layout

    Sources/ZoomScribeCore   sessions, WAV repair, transcript model, corrections, rendering, track merge
    Sources/AudioCapture     process tap, microphone, segment writer, CallRecorder, MeetingDetector
    Sources/Transcription    WhisperKit engine, model downloads, SessionTranscriber
    Sources/ZoomScribe       SwiftUI menu bar app
    Sources/zscli            command-line transcription
    Support/                 Info.plist and entitlements for the app bundle
    scripts/build-app.sh     assembles and signs build/ZoomScribe.app
    scripts/release.sh       Developer ID signing, notarization, DMG
    scripts/make-icon.swift  draws Support/AppIcon.icns
