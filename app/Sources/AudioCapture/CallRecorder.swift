import AVFoundation
import CoreAudio
import Foundation
import ZoomScribeCore

public struct RecorderStatus: Sendable {
    public var elapsed: Double = 0
    /// Peak level of the last second in dBFS, `-inf` when silent.
    public var othersLevel: Float = -.infinity
    public var meLevel: Float = -.infinity
    public var appIsPlaying = false
    public var tapActive = false
    public var micActive = false

    public init() {}
}

public struct RecordingSummary: Sendable {
    public var wallSeconds: Double
    public var othersSeconds: Double
    public var meSeconds: Double
    public var paddedSeconds: Double
    public var tapRebuilds: Int
    public var tapFailures: Int
    public var errors: [String]
}

/// Records one call: the meeting app's output through a process tap ("Others") and
/// the microphone ("Me"), each into 16 kHz mono WAV segments.
///
/// Both tracks follow the wall clock. A tap gets no buffers while the app is silent and
/// is rebuilt when the app's processes or the output device change, so gaps are padded
/// with silence; that keeps "Me" and "Others" aligned for merging later.
/// All methods must be called on the main queue.
public final class CallRecorder {
    public let session: Session
    public let appPrefix: String
    public var onStatus: ((RecorderStatus) -> Void)?
    public var onEvent: ((String) -> Void)?

    private let others: SegmentWriter
    private let me: SegmentWriter?
    private let mic: MicCapture?
    private var tap: TapSession?
    private var tapKey: String?
    private var timer: DispatchSourceTimer?
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var started = Date()
    private var rebuilds = 0
    private var failures = 0
    private var lastCallbacks = 0
    private var idleTicks = 0
    private var watchdogRebuilds = 0
    private var errors: [String] = []
    private var status = RecorderStatus()

    public init(session: Session, appPrefix: String = "us.zoom", recordMicrophone: Bool = true,
                segmentSeconds: Int = 300) throws {
        self.session = session
        self.appPrefix = appPrefix
        others = try SegmentWriter(directory: session.trackFolder(.others), segmentSeconds: segmentSeconds)
        if recordMicrophone {
            me = try SegmentWriter(directory: session.trackFolder(.me), segmentSeconds: segmentSeconds)
            mic = MicCapture()
        } else {
            me = nil
            mic = nil
        }
    }

    public var elapsed: Double { Date().timeIntervalSince(started) }

    public func start() {
        started = Date()
        if let mic, let me {
            mic.onEvent = { [weak self] in self?.event($0) }
            do {
                try mic.start { me.append($0) }
            } catch {
                event("Microphone not recorded: \(error)")
            }
        }
        refreshTap()
        listen(kAudioHardwarePropertyProcessObjectList)
        listen(kAudioHardwarePropertyDefaultOutputDevice)

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    @discardableResult
    public func stop() -> RecordingSummary {
        timer?.cancel()
        timer = nil
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, .main, block)
        }
        listeners.removeAll()
        mic?.stop()
        tap?.stop()
        tap = nil
        let wall = elapsed
        // Pad both tracks to the same end time so they line up exactly.
        others.padTo(seconds: wall)
        me?.padTo(seconds: wall)
        others.finish()
        me?.finish()
        let o = others.stats()
        let m = me?.stats()
        for e in [o.error, m?.error].compactMap({ $0 }) { errors.append(e) }
        return RecordingSummary(wallSeconds: wall, othersSeconds: o.written, meSeconds: m?.written ?? 0,
                                paddedSeconds: o.padded, tapRebuilds: rebuilds, tapFailures: failures,
                                errors: errors)
    }

    // MARK: - Internals

    private func event(_ message: String) {
        onEvent?(message)
    }

    private func listen(_ selector: AudioObjectPropertySelector) {
        var address = propertyAddress(selector)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refreshTap() }
        if AudioObjectAddPropertyListenerBlock(systemObject, &address, .main, block) == noErr {
            listeners.append((address, block))
        }
    }

    private func matchingProcesses() -> [AudioProcess] {
        ((try? audioProcesses()) ?? []).filter { $0.bundleID.hasPrefix(appPrefix) && $0.pid != getpid() }
    }

    /// (Re)creates the tap when the meeting app's processes or the output device change.
    private func refreshTap(force: Bool = false) {
        let matches = matchingProcesses()
        let output = try? defaultOutputDevice()
        let key = matches.map { String($0.objectID) }.sorted().joined(separator: ",") + "|" + (output?.uid ?? "")
        guard force || key != tapKey else { return }
        tapKey = key
        if let old = tap {
            old.stop()
            tap = nil
            rebuilds += 1
        }
        lastCallbacks = 0
        idleTicks = 0
        others.padTo(seconds: elapsed)
        guard !matches.isEmpty else { return }
        do {
            let writer = others
            tap = try TapSession(target: .processes(matches.map(\.objectID))) { writer.append($0) }
        } catch {
            failures += 1
            event("Could not capture the meeting audio: \(error)")
        }
    }

    private func tick() {
        let matches = matchingProcesses()
        let playing = matches.contains { $0.isRunningOutput }

        if let tap {
            let callbacks = tap.counters().callbacks
            idleTicks = callbacks == lastCallbacks ? idleTicks + 1 : 0
            lastCallbacks = callbacks
            if idleTicks >= 2 { others.padTo(seconds: elapsed) }   // app silent: no buffers arrive
            if idleTicks >= 3, playing, watchdogRebuilds < 3 {
                watchdogRebuilds += 1
                event("Meeting audio stalled, reconnecting")
                refreshTap(force: true)
            }
        } else {
            others.padTo(seconds: elapsed)
        }
        if let me, mic?.isRunning != true { me.padTo(seconds: elapsed) }

        status.elapsed = elapsed
        status.othersLevel = dBFS(others.takeWindowPeak())
        status.meLevel = me.map { dBFS($0.takeWindowPeak()) } ?? -.infinity
        status.appIsPlaying = playing
        status.tapActive = tap != nil
        status.micActive = mic?.isRunning == true
        onStatus?(status)
    }
}
