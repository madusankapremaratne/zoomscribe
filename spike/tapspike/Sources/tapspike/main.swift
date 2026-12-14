// tapspike: M0 spike for the ZoomScribe Mac app.
// Records one app's audio output with a Core Audio process tap (no BlackHole)
// into 16 kHz mono WAV segments that zoomscribe.py can transcribe.

import AVFoundation
import CoreAudio
import Foundation

let usage = """
usage:
  tapspike list
      List processes that Core Audio knows about, with bundle IDs.
  tapspike record [--app us.zoom] [--out DIR] [--seconds N] [--segment 300] [--bundle-mode]
      Record the audio output of every process whose bundle ID starts with --app
      (or whose process name equals it, e.g. --app afplay for a quick test).
      --bundle-mode taps by bundle ID with process restore (macOS 26+) instead of
      by process ID, to test whether the tap survives an app restart on its own.
      Ctrl-C stops. Default output: ~/ZoomScribe/sessions/spike-<date>-<time>/
"""

func timestamp(_ seconds: Double) -> String {
    let s = Int(seconds)
    return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
}

final class Recorder {
    let appPrefix: String
    let bundleMode: Bool
    let writer: SegmentWriter
    let started = Date()
    private var session: TapSession?
    private var sessionKey: String?
    private var seenBundleIDs = Set<String>()
    private var rebuilds = 0
    private var failures = 0
    private var quietWhilePlaying = 0
    private var warnedPermission = false
    private var lastTick = Date()
    private var stalls = 0
    // IO proc watchdog: a tap that exists but never calls back is the failure seen
    // when the tap was created while the permission prompt was still open.
    private var lastCallbackCount = 0
    private var noCallbackTicks = 0
    private var watchdogRebuilds = 0
    private var totalCallbacks = 0
    private var totalEmpty = 0
    private var totalTapFrames = 0

    init(appPrefix: String, bundleMode: Bool, writer: SegmentWriter) {
        self.appPrefix = appPrefix
        self.bundleMode = bundleMode
        self.writer = writer
    }

    var elapsed: Double { Date().timeIntervalSince(started) }

    func log(_ message: String) {
        print("\r\u{1B}[K[\(timestamp(elapsed))] \(message)")
    }

    func tick() {
        let now = Date()
        if now.timeIntervalSince(lastTick) > 3 { stalls += 1; log("main loop stalled \(String(format: "%.1f", now.timeIntervalSince(lastTick)))s (sleep?)") }
        lastTick = now

        let processes = (try? audioProcesses()) ?? []
        let matches = processes.filter { ($0.bundleID.hasPrefix(appPrefix) || $0.name == appPrefix) && $0.pid != getpid() }
        let output = try? defaultOutputDevice()
        let outputUID = output?.uid ?? "none"

        let key: String
        if bundleMode {
            // Keep every bundle ID we have seen, so a quit-and-relaunch does not
            // change the key: that is what process restore is supposed to handle.
            seenBundleIDs.formUnion(matches.map(\.bundleID))
            key = seenBundleIDs.sorted().joined(separator: ",") + "|" + outputUID
        } else {
            key = matches.map { String($0.objectID) }.sorted().joined(separator: ",") + "|" + outputUID
        }

        if key != sessionKey {
            rebuild(matches: matches, outputName: output?.name ?? "none", key: key)
        }
        if session == nil { writer.padTo(seconds: elapsed) }

        var callbacks = 0
        if let session {
            let c = session.counters()
            callbacks = c.callbacks
            noCallbackTicks = c.callbacks == lastCallbackCount ? noCallbackTicks + 1 : 0
            lastCallbackCount = c.callbacks
            // A tap gets no IO callbacks at all while the tapped app is not playing,
            // so pad the timeline with silence. Only no callbacks *while playing* is a fault.
            if noCallbackTicks >= 2 { writer.padTo(seconds: elapsed) }
            let playingNow = matches.contains { $0.isRunningOutput }
            if noCallbackTicks >= 3 && playingNow {
                if watchdogRebuilds < 3 {
                    watchdogRebuilds += 1
                    log("app is playing but the tap delivered nothing for 3 s; rebuilding tap (watchdog \(watchdogRebuilds)/3)")
                    rebuild(matches: matches, outputName: output?.name ?? "none", key: key)
                } else if noCallbackTicks == 3 {
                    log("app is playing but the tap still delivers nothing after 3 rebuilds")
                }
            }
        }

        let level = dBFS(writer.takeWindowPeak())
        let playing = matches.contains { $0.isRunningOutput }
        if session != nil, playing, level < -90 {
            quietWhilePlaying += 1
            if quietWhilePlaying == 5, !warnedPermission {
                warnedPermission = true
                log("WARNING: the app reports it is playing audio but the tap hears digital silence for 5s. "
                    + "Likely missing permission: System Settings > Privacy & Security > "
                    + "Screen & System Audio Recording > System Audio Recording Only, enable your terminal app.")
            }
        } else if level > -90 {
            quietWhilePlaying = 0
        }

        let bars = level.isFinite ? max(0, min(30, Int((level + 60) / 2))) : 0
        let meter = String(repeating: "#", count: bars) + String(repeating: ".", count: 30 - bars)
        let levelText = level.isFinite ? String(format: "%6.1f dBFS", level) : "  -inf dBFS"
        let state = session == nil ? "waiting" : (playing ? "playing" : "idle (padding)")
        let stats = writer.stats()
        print("\r\u{1B}[K[\(timestamp(elapsed))] \(stats.segment) \(state) [\(meter)] \(levelText) cb \(callbacks)", terminator: "")
        fflush(stdout)
    }

    private func rebuild(matches: [AudioProcess], outputName: String, key: String) {
        if let old = session {
            collectCounters(old)
            old.stop()
            session = nil
            rebuilds += 1
        }
        lastCallbackCount = 0
        noCallbackTicks = 0
        sessionKey = key
        if matches.isEmpty && !(bundleMode && !seenBundleIDs.isEmpty) {
            log("no audio process matching '\(appPrefix)'. Waiting (writing silence to keep the timeline).")
            return
        }
        let described = matches.map { "\($0.name) pid \($0.pid) \($0.bundleID)" }.joined(separator: "; ")
        writer.padTo(seconds: elapsed)   // fill the gap before the new tap's first buffer
        let t0 = Date()
        do {
            let target: TapSession.Target = bundleMode
                ? .bundleIDs(seenBundleIDs.sorted())
                : .processes(matches.map(\.objectID))
            let writer = self.writer
            session = try TapSession(target: target) { writer.append($0) }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            log("tap started in \(ms) ms on output '\(outputName)', format \(session!.format.sampleRate) Hz "
                + "\(session!.format.channelCount) ch: \(described.isEmpty ? seenBundleIDs.sorted().joined(separator: ", ") : described)")
        } catch {
            failures += 1
            log("tap failed: \(error)")
        }
    }

    private func collectCounters(_ session: TapSession) {
        let c = session.counters()
        totalCallbacks += c.callbacks
        totalEmpty += c.empty
        totalTapFrames += c.frames
    }

    func finish() {
        if let session { collectCounters(session) }
        session?.stop()
        session = nil
        writer.finish()
        let s = writer.stats()
        let wall = elapsed
        print("\n")
        print("Summary")
        print("  folder          \(writer.directory.path)")
        print("  wall time       \(String(format: "%.1f", wall)) s")
        print("  audio written   \(String(format: "%.1f", s.written)) s (drift \(String(format: "%+.2f", s.written - wall)) s)")
        print("  silence padded  \(String(format: "%.1f", s.padded)) s")
        print("  loud / silent   \(s.loud) s / \(s.silent) s (silent = peak below -50 dBFS)")
        print("  max peak        \(String(format: "%.1f", dBFS(s.maxPeak))) dBFS")
        print("  tap rebuilds    \(rebuilds) (watchdog \(watchdogRebuilds)), failures \(failures), main loop stalls \(stalls)")
        print("  IO callbacks    \(totalCallbacks) (empty \(totalEmpty)), tap frames \(totalTapFrames)")
        if let error = s.error { print("  last error      \(error)") }
        print("\nTranscribe with:\n  .venv/bin/python zoomscribe.py transcribe \(writer.directory.path)")
    }
}

// MARK: - Commands

func listProcesses() throws {
    let output = try defaultOutputDevice()
    print("Default output device: \(output.name) (\(output.uid))\n")
    print(String(format: "%-8@ %-7@ %-8@ %-28@ %@", "objectID", "pid", "playing", "name", "bundle ID"))
    for p in try audioProcesses().sorted(by: { $0.bundleID < $1.bundleID }) {
        print(String(format: "%-8d %-7d %-8@ %-28@ %@", p.objectID, p.pid, p.isRunningOutput ? "yes" : "",
                     String(p.name.prefix(28)), p.bundleID))
    }
}

func runRecord(_ args: [String]) throws -> Never {
    var app = "us.zoom"
    var out: String?
    var seconds: Double?
    var segment = 300
    var bundleMode = false
    var i = 0
    while i < args.count {
        let arg = args[i]
        func value() -> String {
            i += 1
            guard i < args.count else { fputs("missing value for \(arg)\n\(usage)\n", stderr); exit(2) }
            return args[i]
        }
        switch arg {
        case "--app": app = value()
        case "--out": out = value()
        case "--seconds": seconds = Double(value())
        case "--segment": segment = Int(value()) ?? 300
        case "--bundle-mode": bundleMode = true
        default: fputs("unknown option \(arg)\n\(usage)\n", stderr); exit(2)
        }
        i += 1
    }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let home = ProcessInfo.processInfo.environment["ZOOMSCRIBE_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ZoomScribe")
    let directory = out.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        ?? home.appendingPathComponent("sessions/spike-\(formatter.string(from: Date()))")

    let writer = try SegmentWriter(directory: directory, segmentSeconds: segment)
    let recorder = Recorder(appPrefix: app, bundleMode: bundleMode, writer: writer)
    print("Recording audio of '\(app)*' to \(directory.path)\(bundleMode ? " (bundle mode)" : "")")
    print("Tell everyone on the call that you are recording. Ctrl-C to stop.\n")

    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM] {
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler { recorder.finish(); exit(0) }
        source.resume()
        sources.append(source)
    }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: 1.0)
    timer.setEventHandler {
        recorder.tick()
        if let seconds, recorder.elapsed >= seconds { recorder.finish(); exit(0) }
    }
    timer.resume()
    withExtendedLifetime((sources, timer)) { dispatchMain() }
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case "list": try listProcesses()
    case "record": try runRecord(Array(arguments.dropFirst()))
    default: print(usage)
    }
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
