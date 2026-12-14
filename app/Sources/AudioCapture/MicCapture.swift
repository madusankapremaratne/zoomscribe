import AVFoundation
import Foundation

/// Captures the default input device (your microphone) with AVAudioEngine.
/// Restarts itself when the input device changes (e.g. AirPods connect).
public final class MicCapture {
    public enum Failure: Error, CustomStringConvertible {
        case noInputDevice
        public var description: String { "No microphone available" }
    }

    private var engine = AVAudioEngine()
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var configObserver: NSObjectProtocol?
    public var onEvent: ((String) -> Void)?
    public private(set) var isRunning = false

    public init() {}

    public static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    public static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        self.onBuffer = onBuffer
        try startEngine()
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, self.isRunning, (note.object as? AVAudioEngine) === self.engine else { return }
            self.restart()
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInputDevice }
        let deliver = onBuffer
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            // The engine reuses its buffers; hand a copy to the writer queue.
            if let copy = copyBuffer(buffer) { deliver?(copy) }
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    private func restart() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        do {
            try startEngine()
            onEvent?("Microphone changed, capture restarted")
        } catch {
            isRunning = false
            onEvent?("Microphone capture stopped: \(error)")
        }
    }

    public func stop() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }
}
