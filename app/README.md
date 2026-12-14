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

## Layout

    Sources/ZoomScribeCore   sessions, session.json, WAV header repair (no audio, no UI)
    Sources/AudioCapture     process tap, microphone, segment writer, CallRecorder, MeetingDetector
    Sources/ZoomScribe       SwiftUI menu bar app
    Support/                 Info.plist and entitlements for the app bundle
    scripts/build-app.sh     assembles and signs build/ZoomScribe.app
