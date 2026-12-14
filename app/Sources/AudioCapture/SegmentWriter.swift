import AVFoundation
import Foundation

/// Converts tap buffers to 16 kHz mono and writes seg_000.wav, seg_001.wav, ...
/// in the same layout zoomscribe.py's `transcribe` command reads.
/// All work happens on one serial queue, off the audio IO thread.
final class SegmentWriter {
    static let sampleRate = 16_000.0

    let directory: URL
    let segmentFrames: AVAudioFramePosition
    let queue = DispatchQueue(label: "zoomscribe.writer")
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                          channels: 1, interleaved: false)!
    private var file: AVAudioFile?
    private var segmentIndex = 0
    private var framesInSegment: AVAudioFramePosition = 0
    private var converter: AVAudioConverter?

    // Stats, read on `queue`.
    private(set) var framesWritten: AVAudioFramePosition = 0
    private(set) var framesPadded: AVAudioFramePosition = 0
    private(set) var windowPeak: Float = 0
    private(set) var silentSeconds = 0
    private(set) var loudSeconds = 0
    private(set) var maxPeak: Float = 0
    private var windowFrames: AVAudioFramePosition = 0
    private var secondPeak: Float = 0
    private(set) var lastError: String?

    init(directory: URL, segmentSeconds: Int) throws {
        self.directory = directory
        segmentFrames = AVAudioFramePosition(segmentSeconds) * AVAudioFramePosition(Self.sampleRate)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var secondsWritten: Double { Double(framesWritten) / Self.sampleRate }
    var currentSegmentName: String { String(format: "seg_%03d.wav", segmentIndex) }

    func append(_ buffer: AVAudioPCMBuffer) {
        queue.async { self.convertAndWrite(buffer) }
    }

    /// Pads with silence up to `seconds` of audio so the file timeline keeps
    /// matching the wall clock while no tap is running (Zoom not started yet,
    /// or between a teardown and a rebuild).
    func padTo(seconds: Double) {
        queue.async {
            var remaining = AVAudioFramePosition(seconds * Self.sampleRate) - self.framesWritten
            guard remaining > AVAudioFramePosition(0.2 * Self.sampleRate) else { return }
            while remaining > 0 {
                let n = AVAudioFrameCount(min(remaining, 16_000))
                guard let silence = AVAudioPCMBuffer(pcmFormat: self.outFormat, frameCapacity: n) else { return }
                silence.frameLength = n
                if let data = silence.floatChannelData { memset(data[0], 0, Int(n) * MemoryLayout<Float>.size) }
                self.write(silence)
                self.framesPadded += AVAudioFramePosition(n)
                remaining -= AVAudioFramePosition(n)
            }
        }
    }

    /// Stats snapshot, safe to call from any thread.
    func stats() -> (written: Double, padded: Double, silent: Int, loud: Int, maxPeak: Float, segment: String, error: String?) {
        queue.sync {
            (Double(framesWritten) / Self.sampleRate, Double(framesPadded) / Self.sampleRate,
             silentSeconds, loudSeconds, maxPeak, currentSegmentName, lastError)
        }
    }

    /// Returns the peak of the last metering window and resets it.
    func takeWindowPeak() -> Float {
        queue.sync {
            let p = windowPeak
            windowPeak = 0
            return p
        }
    }

    func finish() {
        queue.sync { file = nil }   // AVAudioFile finalizes the WAV header on release
    }

    private func convertAndWrite(_ input: AVAudioPCMBuffer) {
        if converter == nil || converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: outFormat)
            converter?.downmix = true
        }
        guard let converter else { lastError = "no converter for \(input.format)"; return }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * Self.sampleRate / input.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error {
            lastError = error?.localizedDescription ?? "conversion failed"
            return
        }
        if output.frameLength > 0 { write(output) }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        do {
            if file == nil { try openSegment() }
            try file?.write(from: buffer)
        } catch {
            lastError = "write failed: \(error)"
            return
        }
        let p = peak(buffer)
        windowPeak = max(windowPeak, p)
        maxPeak = max(maxPeak, p)
        secondPeak = max(secondPeak, p)
        framesWritten += AVAudioFramePosition(buffer.frameLength)
        framesInSegment += AVAudioFramePosition(buffer.frameLength)
        windowFrames += AVAudioFramePosition(buffer.frameLength)
        if windowFrames >= AVAudioFramePosition(Self.sampleRate) {
            if dBFS(secondPeak) < -50 { silentSeconds += 1 } else { loudSeconds += 1 }
            windowFrames = 0
            secondPeak = 0
        }
        if framesInSegment >= segmentFrames {
            file = nil
            segmentIndex += 1
            framesInSegment = 0
        }
    }

    private func openSegment() throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        file = try AVAudioFile(forWriting: directory.appendingPathComponent(currentSegmentName),
                               settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }
}
