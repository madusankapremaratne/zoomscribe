# ZoomScribe for Mac: app plan

**Status (2026-12-14):** M0 to M5 are implemented on stacked branches (`m0-capture-spike` through
`m5-packaging`). Verified: capture with a browser as the source, WhisperKit transcription of a real
recording, unit tests. Not yet verified: a real Zoom call (M0 checklist), the UI on screen, and a
notarized release (needs a Developer ID). See `app/README.md` and `app/RELEASING.md`.

## 1. What exists today

A single-file Python CLI (`zoomscribe.py`, ~285 lines) plus `setup.sh`:

| Stage | How it works now | Pain for a normal user |
|---|---|---|
| Install | `setup.sh`: Homebrew, ffmpeg, BlackHole 2ch cask, Python venv with faster-whisper | Needs Homebrew, Terminal, a kernel-level audio driver, sometimes a reboot |
| Routing | Manual Multi-Output Device in Audio MIDI Setup, Zoom speaker set to it | Fiddly, breaks when headphones change, volume keys stop working on Multi-Output |
| Capture | `ffmpeg -f avfoundation` on BlackHole → 16 kHz mono WAV, 5-min segments in `~/ZoomScribe/sessions/<YYYYMMDD-HHMM>/` | Only remote voices; your own mic is missing |
| Transcribe | faster-whisper (`small.en` default, `large-v3` for careful pass), VAD, beam 5, word timestamps, vocab as `initial_prompt` + `hotwords` | Separate manual step; model download is invisible |
| Post-process | `corrections.tsv` regex replace (whole word, case-insensitive); words with prob < 0.5 marked `[?]`; segments with low logprob listed under "Needs review" | Review means reading Markdown and hunting through WAVs by hand |
| Output | `transcript.md`, `transcript.srt` | No viewer, no search, no playback |

The valuable, tested core is small and pure: device parsing, vocab/corrections loading, `apply_corrections`, `segment_text`, `needs_review`, `render_markdown`, `render_srt`, `stamp`. That logic ports directly.

Issues noticed in the current code (worth fixing regardless of the app):
- README says `transcribe` with no argument uses the latest session, but `session` is a required positional.
- README says output goes to `~/ZoomScribe/<session>/`; the code writes to `~/ZoomScribe/sessions/<session>/`.
- The Whisper prompt hardcodes "Meeting about norms, agents and security." That should be a per-session or configurable topic.
- `vocabulary.local.txt` is mentioned in `vocabulary.txt` and `.gitignore` but never loaded.
- SRT output does not get `[?]` marks but does get corrections; Markdown corrections run after `[?]` insertion, so a correction like `Coin E` will not match `Coin[?] E[?]` (the test works around this).

## 2. Goal of the Mac app

A signed, double-clickable menu bar app that records a Zoom call (both sides) and produces a reviewed transcript, with no Homebrew, no BlackHole, no Terminal, and still 100% on-device.

Non-goals for v1: cloud transcription, meeting bots, calendar integration, summaries by a remote LLM, Windows.

## 3. Key technical decisions

### 3.1 Native Swift + SwiftUI, not a wrapped Python CLI
Bundling Python + ffmpeg + faster-whisper inside an .app is possible (py2app/PyInstaller) but heavy (~1 GB with CTranslate2 and models), slow to launch, and painful to sign and notarize. A native app gets direct access to the audio APIs below, which is the main reason to build an app at all.

### 3.2 Capture: Core Audio process taps instead of BlackHole
macOS 14.2+ exposes `AudioHardwareCreateProcessTap` / `CATapDescription`. The app can tap the audio output of the `zoom.us` process (and its helper `us.zoom.caphost`) directly. Effects:
- No virtual driver, no Multi-Output Device, no change to the user's speaker setup.
- Only Zoom is captured, not Slack pings or music.
- Requires the "System Audio Recording" permission (`NSAudioCaptureUsageDescription`), granted once.

Microphone is captured separately with `AVAudioEngine` input. Two tracks are written:
- `remote.wav` (Zoom output) and `local.wav` (your mic), both 16 kHz mono, segmented every 5 minutes like today.

Two tracks give a cheap, reliable speaker split: "Me" vs "Others", which the README lists as a limitation today. Echo bleed from speakers into the mic is handled by preferring the remote track when both have speech at the same time (simple energy gate), and advising headphones.

Fallback: ScreenCaptureKit audio capture (filter by the Zoom app) if process taps misbehave on a given macOS version. Keep the capture layer behind a `CaptureSource` protocol so either can be swapped.

### 3.3 Transcription engine: WhisperKit, behind a protocol
- **Primary: WhisperKit** (Swift package, Core ML, runs on the Neural Engine). Supports word timestamps and token log-probabilities, which the `[?]` and "Needs review" logic depends on. Supports prompt tokens for the vocabulary list.
- **Optional: Apple SpeechAnalyzer / SpeechTranscriber** (macOS 26+). No model download, very fast, but weaker per-word confidence and vocabulary biasing; offer as a "Fast" mode once evaluated.
- Define `TranscriptionEngine` returning the same `Segment { start, end, text, words[(word, prob)], avgLogprob, noSpeechProb }` the Python code uses, so rendering and review logic are engine-independent.

Model handling: download on first use into `~/Library/Application Support/ZoomScribe/Models`, with a size/progress UI. Defaults mirror the CLI: a small English model for the quick pass, large-v3 (turbo) for the careful pass.

Apple Silicon only for v1 (Intel Macs would be very slow on large models).

### 3.4 Storage stays compatible with the CLI
Keep `~/ZoomScribe/sessions/<id>/` with `seg_*.wav`, `transcript.md`, `transcript.srt`, plus a `session.json` (metadata, tracks, model used, edits). The Python CLI can still transcribe app recordings, and old CLI sessions appear in the app.

Vocabulary and corrections move to `~/ZoomScribe/vocabulary.txt` and `corrections.tsv`, editable in the app, imported from the repo files on first launch.

## 4. Features by milestone

### M0. Capture spike (1 to 2 days)
- Command-line Swift target that taps `zoom.us` and writes a WAV. Verify: permission prompt, audio while Zoom is muted/unmuted, headphones switched mid-call, Zoom restart mid-call (tap must re-attach to the new PID).
- Exit criterion: 30-minute real call recorded cleanly on the target macOS version. This is the riskiest part, so it goes first.

### M1. Menu bar recorder
- `MenuBarExtra` app, no Dock icon by default.
- States: Idle, Zoom meeting detected, Recording (elapsed time, live level meters for Me/Others), Transcribing (progress).
- Meeting detection: watch for the `us.zoom.caphost` process / Zoom audio activity via `NSWorkspace` and Core Audio; show a notification "Zoom call started. Record?" (never auto-record silently).
- Consent reminder shown when recording starts, with an optional "copy consent message" button for the Zoom chat.
- Segmented writing (5 min) so a crash loses little; on relaunch, detect unfinished sessions and offer to finalize them.
- Global shortcut to start/stop.
- Replaces `devices`, `test` and `record` commands. The `test` command becomes a "Check audio" button in onboarding that shows live levels.

### M2. Transcription pipeline
- Port pure logic to a `ZoomScribeCore` Swift package: `loadVocab`, `loadCorrections`, `applyCorrections`, `segmentText`, `needsReview`, `renderMarkdown`, `renderSRT`, `stamp`. Port `tests/test_zoomscribe.py` cases one to one as XCTest/Swift Testing so behavior matches.
- Fix the corrections-vs-`[?]` ordering while porting (apply corrections to words before marking).
- Auto-transcribe when recording stops (setting), background queue, cancellable, resumable per segment.
- Merge two tracks into one timeline with `Me:` / `Others:` labels.
- Configurable topic line for the prompt instead of the hardcoded one.
- Export Markdown, SRT, plain text, and copy to clipboard.

### M3. Transcript viewer and review
- Main window: session list (date, duration, status) and transcript pane.
- Click any line to play the audio from that timestamp; `[?]` words highlighted.
- "Needs review" sidebar: step through flagged segments, play, edit inline. Edits saved to `session.json` and re-rendered to `.md`/`.srt`.
- "Add to corrections" from a selected word: turns a fix into a `corrections.tsv` rule for future calls.
- Re-transcribe a session or a single segment with the large model.
- Full-text search across sessions.

### M4. Settings and onboarding
- Onboarding: permissions (System Audio Recording, Microphone, Notifications), model download, "Check audio" test call.
- Settings: storage folder, models, language, segment length, auto-transcribe, keep or delete audio after N days, vocabulary and corrections editors (table views, not raw TSV).
- Launch at login (`SMAppService`).

### M5. Packaging and release
- Developer ID signing + notarization, distributed as DMG; Sparkle for updates.
- Hardened runtime with audio input and audio capture entitlements. App Store sandbox compatibility of process taps needs checking; not a v1 target.
- Minimum OS: macOS 14.4 (process taps stable). Raise to 26 only if SpeechAnalyzer becomes the default.

### Later (v2 ideas)
- Speaker diarization among remote participants (e.g. a local pyannote-style Core ML model).
- On-device summary and action items via Apple Foundation Models framework (macOS 26+), still local.
- Support for Teams, Meet (browser tab), Webex: the process tap approach generalizes by choosing the target app.
- Live captions during the call (streaming WhisperKit).

## 5. Proposed project layout

```
ZoomScribe.xcodeproj
App/                      SwiftUI app target (MenuBarExtra, windows, onboarding)
Packages/ZoomScribeCore/  pure logic: models, corrections, rendering, review rules (+ tests ported from Python)
Packages/AudioCapture/    CaptureSource protocol, ProcessTapSource, ScreenCaptureKitSource, MicSource, SegmentedWavWriter
Packages/Transcription/   TranscriptionEngine protocol, WhisperKitEngine, SpeechAnalyzerEngine, ModelManager
cli/                      existing zoomscribe.py kept working for power users
```

## 6. Risks and open questions

| Risk | Mitigation |
|---|---|
| Process tap API behavior changes across macOS releases; Zoom spawns audio in a helper process | M0 spike first; tap by bundle ID and helper PIDs; ScreenCaptureKit fallback |
| WhisperKit word probabilities differ from faster-whisper, so the 0.5 / -1.0 thresholds may flag too much or too little | Calibrate thresholds on a few real recordings in M2; make them settings |
| Mic echo duplicates remote speech in the local track | Prefer remote track on overlap; recommend headphones; optional AEC via voice processing I/O |
| Large model download size (~1.5 GB) | Small model by default, large optional, clear progress UI |
| Recording consent laws | Mandatory reminder on start; never auto-record without a click |

Decisions to confirm before M1:
1. Native Swift rewrite (recommended) vs. shipping the Python CLI inside an app wrapper.
2. Minimum macOS version (14.4 recommended).
3. Whether to keep the BlackHole path as an advanced fallback or drop it.
4. Distribution: direct download (recommended) vs. Mac App Store.

## 7. Rough effort

| Milestone | Estimate (one developer) |
|---|---|
| M0 capture spike | 2 days |
| M1 menu bar recorder | 1 week |
| M2 transcription + core port | 1 week |
| M3 viewer and review | 1 to 2 weeks |
| M4 settings and onboarding | 3 to 4 days |
| M5 signing, notarization, updates | 2 to 3 days |
| **Total to v1** | **about 5 to 6 weeks** |
