import AVFoundation
import CoreAudio
import Foundation

/// One live process tap: tap object + private aggregate device + IO proc.
/// Tear down and build a new one when the tapped processes or output device change.
final class TapSession {
    enum Target {
        /// Tap these process objects (macOS 14.2+). Must be rebuilt when Zoom restarts.
        case processes([AudioObjectID])
        /// Tap by bundle ID with process restore (macOS 26+). Should survive restarts.
        case bundleIDs([String])
    }

    private(set) var format = AVAudioFormat()
    private(set) var outputUID = ""
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "zoomscribe.tap.io", qos: .userInteractive)

    /// IO proc diagnostics. Written on ioQueue, read via `counters()`.
    private let lock = NSLock()
    private var callbacks = 0
    private var emptyCallbacks = 0
    private var frames = 0

    func counters() -> (callbacks: Int, empty: Int, frames: Int) {
        lock.lock(); defer { lock.unlock() }
        return (callbacks, emptyCallbacks, frames)
    }

    /// Whether Core Audio reports the private aggregate device as running.
    var isDeviceRunning: Bool {
        guard aggregateID != kAudioObjectUnknown else { return false }
        return ((try? getValue(aggregateID, kAudioDevicePropertyDeviceIsRunningSomewhere, initial: UInt32(0))) ?? 0) != 0
    }

    init(target: Target, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let description: CATapDescription
        switch target {
        case .processes(let ids):
            description = CATapDescription(stereoMixdownOfProcesses: ids)
        case .bundleIDs(let ids):
            // bundleIDs / processRestoreEnabled exist only in the macOS 26 SDK (Swift 6.2+).
            #if compiler(>=6.2)
            guard #available(macOS 26.0, *) else {
                throw CoreAudioError(call: "bundle-ID taps need macOS 26", status: -1)
            }
            description = CATapDescription(stereoMixdownOfProcesses: [])
            description.bundleIDs = ids
            description.isProcessRestoreEnabled = true
            #else
            _ = ids
            throw CoreAudioError(call: "bundle-ID taps need the macOS 26 SDK", status: -1)
            #endif
        }
        description.name = "ZoomScribe"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        try check(AudioHardwareCreateProcessTap(description, &tapID), "AudioHardwareCreateProcessTap")

        do {
            var asbd = try getValue(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
            guard let format = AVAudioFormat(streamDescription: &asbd) else {
                throw CoreAudioError(call: "AVAudioFormat(tap format)", status: -1)
            }
            self.format = format

            let output = try defaultOutputDevice()
            outputUID = output.uid
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "ZoomScribe tap",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: output.uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                ]],
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID),
                      "AudioHardwareCreateAggregateDevice")

            let tapFormat = format
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { [weak self] _, input, _, _, _ in
                let view = AVAudioPCMBuffer(pcmFormat: tapFormat, bufferListNoCopy: input, deallocator: nil)
                let length = Int(view?.frameLength ?? 0)
                if let self {
                    self.lock.lock()
                    self.callbacks += 1
                    if length == 0 { self.emptyCallbacks += 1 }
                    self.frames += length
                    self.lock.unlock()
                }
                guard let view, length > 0, let copy = copyBuffer(view) else { return }
                onBuffer(copy)
            }, "AudioDeviceCreateIOProcIDWithBlock")
            try check(AudioDeviceStart(aggregateID, ioProcID), "AudioDeviceStart")
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        ioProcID = nil
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }
}
