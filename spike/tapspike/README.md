# tapspike: M0 capture spike

Throwaway Swift command-line tool that answers one question before the Mac app is built:
can we record Zoom's audio reliably with a Core Audio process tap, without BlackHole?

It taps every process whose bundle ID starts with `us.zoom` (on this Mac: `us.zoom.xos` and
`us.zoom.caphost`), converts to 16 kHz mono 16-bit WAV, and writes 5-minute `seg_NNN.wav` files
into `~/ZoomScribe/sessions/spike-<date>-<time>/`, the layout `zoomscribe.py transcribe` reads.

## Build

    cd spike/tapspike
    swift build -c release
    BIN=.build/release/tapspike

## Permission (once)

Run it from Terminal (or iTerm). The first `record` should prompt for System Audio Recording.
If it does not, or the tool prints the "digital silence" warning, enable your terminal app in
System Settings, Privacy & Security, Screen & System Audio Recording, "System Audio Recording Only",
then quit and reopen the terminal.

Without the permission the tap still runs but delivers silence. That is what happened when this
was run from an app that had not been granted the permission.

## Commands

    $BIN list                                   # audio processes and bundle IDs; Zoom shows as us.zoom.*
    $BIN record                                 # record Zoom until Ctrl-C
    $BIN record --bundle-mode                   # macOS 26+: tap by bundle ID with process restore
    $BIN record --app afplay --seconds 10       # quick test with any app or process name
    $BIN record --app com.google.Chrome         # e.g. a YouTube tab as a stand-in for Zoom

The live line shows the current segment, whether the app is producing output, and a level meter.
Ctrl-C prints a summary: wall time vs audio written (drift), silence padded, loud/silent seconds,
tap rebuilds and failures.

Then transcribe with the existing CLI:

    cd ../.. && .venv/bin/python zoomscribe.py transcribe ~/ZoomScribe/sessions/spike-...

## Test checklist (exit criterion for M0)

Run each case and note the summary output. M0 passes when 1 to 5 hold.

| # | Case | Expect |
|---|---|---|
| 1 | Quick sanity: start a YouTube video in Chrome first, check the line says `playing`, then `record --app com.google.Chrome --seconds 30` | Meter moves, `cb` climbs, loud seconds > 0, WAV sounds right |
| 2 | Real Zoom call, 30 minutes, default mode | No failures, drift under 1 s, transcript comparable to the BlackHole path |
| 3 | During a call, mute and unmute yourself, someone shares screen with sound | No rebuilds triggered by this, audio continuous |
| 4 | Switch output mid-call (speakers to headphones / AirPods) | One rebuild, short gap padded, recording continues |
| 5 | Start `record` before joining the meeting, then join | Waits, then taps `caphost` when it appears; timeline padded from start |
| 6 | Quit and relaunch Zoom mid-call, default mode | New process IDs detected within about 1 s, tap rebuilt |
| 7 | Same as 6 with `--bundle-mode` | Ideally zero rebuilds: process restore re-attaches by itself |
| 8 | You are heard by others? | Zoom output unaffected (tap is unmuted); your voice is NOT in the file (mic is M1) |
| 9 | Sleep the laptop lid during recording | Stall is reported; note what happens to the file |

## Findings so far (2026-12-14, macOS 27.2.1, Apple Silicon)

- Builds with Swift 6.3. Needs macOS 14.2 minimum (`AudioHardwareCreateProcessTap`).
- The macOS 26 SDK adds `CATapDescription.bundleIDs` and `processRestoreEnabled`, which may remove
  the need to watch for Zoom restarts. Case 7 tests that.
- Zoom's audio processes are `us.zoom.xos` (zoom.us) and `us.zoom.caphost`. The plan's "CptHost"
  name was wrong.
- Tap + private aggregate device starts in about 45 ms. Tap format is 48 kHz stereo float on the
  built-in output; conversion to 16 kHz mono via `AVAudioConverter` works and the WAV is read
  correctly by Python's `wave` module.
- Timeline padding works: 9.0 s written over 9.1 s of wall time across 3 rebuilds.
- **Case 1 passed** (from Terminal, with permission granted): a YouTube video in Microsoft Edge,
  30 s. 2799 IO callbacks, 1,433,088 frames at 48 kHz, 29 loud seconds, peak -7.2 dBFS, no
  rebuilds or failures, drift -0.19 s (time before the first buffer). The WAV is 16 kHz mono
  Int16, 29.86 s, RMS around -30 dB, no clipping.
- Earlier "silent" runs targeted Chrome while the video was actually playing in Edge. `tapspike list`
  with the `playing` column found it at once; the app's meeting detection should rely on the same flag.
- **Tapped audio transcribes cleanly** with the existing CLI: `small.en` on CPU took about 13 s for
  the 30 s clip (first run also downloads the model). Text was accurate; only words clipped at the
  very start and end were flagged `[?]`. faster-whisper 1.2.1 crashes with PyAV 19
  (`metadata_errors` argument removed), so `setup.sh` now pins `av<19`. ctranslate2 suggests its
  experimental MPS backend for about 2x speed on Apple Silicon.
- Not yet verified: a real Zoom call,
  output switching, restart behavior, long-run drift.
- A tap on an app that is not playing gets **no IO callbacks at all**, not silent buffers. The first
  run from Terminal (Chrome idle) therefore wrote 0 s of audio. The spike now pads silence while
  callbacks are absent, and only treats "app reports playing but no callbacks" as a fault (logs it
  and rebuilds the tap, up to 3 times). The app must keep its timeline from a clock, not from
  tap buffers, which also matters for aligning the mic track in M1.
- The first `record` from Terminal blocked about 4.3 s in tap creation, consistent with the
  System Audio Recording permission prompt being shown.
- The live line now shows `cb N` (IO callbacks so far) and the summary shows callback and frame
  totals, so "no audio" can be told apart from "permission missing" (callbacks but digital silence).
- Polling once per second misses the start of very short-lived processes (each `afplay` call is
  a new process). Fine for Zoom, but the app should listen for
  `kAudioHardwarePropertyProcessObjectList` changes instead of polling.
