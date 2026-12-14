import AppKit
import AVFoundation
import CoreAudio
import Foundation

/// Checks System Audio Recording without a Zoom call: plays a sound in this app and
/// taps this app's own output. Creating the tap also makes macOS ask for the permission.
public enum SystemAudioCheck {
    public enum Result: Equatable, Sendable {
        /// The tap heard the test sound.
        case working(peakDBFS: Float)
        /// The tap ran but delivered digital silence: the permission is off.
        case silent
        /// No audio callbacks at all, or the tap could not be created.
        case failed(String)
    }

    @MainActor
    public static func run(seconds: Double = 2.5) async -> Result {
        // Become an audio client first, so Core Audio has a process object for us.
        let sound = NSSound(named: "Glass") ?? NSSound(named: "Ping")
        sound?.volume = 0.6
        sound?.play()
        try? await Task.sleep(nanoseconds: 300_000_000)

        guard let me = try? ownProcessObject() else {
            return .failed("This app is not registered as an audio process yet. Try again.")
        }
        let meter = PeakMeter()
        let tap: TapSession
        do {
            tap = try TapSession(target: .processes([me])) { meter.add($0) }
        } catch {
            return .failed("\(error)")
        }
        defer { tap.stop() }

        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            sound?.stop()
            sound?.play()
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        let callbacks = tap.counters().callbacks
        let peak = meter.peak
        if callbacks == 0 { return .failed("The tap delivered no audio.") }
        return dBFS(peak) > -60 ? .working(peakDBFS: dBFS(peak)) : .silent
    }

    static func ownProcessObject() throws -> AudioObjectID {
        var pid = getpid()
        var address = propertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(systemObject, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object),
                  "TranslatePIDToProcessObject")
        guard object != kAudioObjectUnknown else { throw CoreAudioError(call: "TranslatePIDToProcessObject", status: -1) }
        return object
    }
}

/// Microphone level for the onboarding check.
public final class MicLevelCheck {
    private let mic = MicCapture()
    private let meter = PeakMeter()
    public init() {}

    public func start() throws {
        let meter = self.meter
        try mic.start { meter.add($0) }
    }

    /// Peak since the last call, in dBFS.
    public func takeLevel() -> Float { dBFS(meter.take()) }

    public func stop() { mic.stop() }
}

final class PeakMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var overall: Float = 0
    private var window: Float = 0

    func add(_ buffer: AVAudioPCMBuffer) {
        let p = AudioCapture.peak(buffer)
        lock.lock()
        overall = max(overall, p)
        window = max(window, p)
        lock.unlock()
    }

    var peak: Float {
        lock.lock(); defer { lock.unlock() }
        return overall
    }

    func take() -> Float {
        lock.lock(); defer { lock.unlock() }
        let p = window
        window = 0
        return p
    }
}
