import Foundation

/// Minimal RIFF/WAVE header reading and repair. A WAV being written when the app
/// crashes keeps its samples on disk but has a stale size in its header, so most
/// readers see it as empty. `repairHeader` rewrites the sizes from the file length.
public enum WavFile {
    public struct Info: Equatable, Sendable {
        public var channels: Int
        public var sampleRate: Int
        public var bitsPerSample: Int
        public var blockAlign: Int
        public var dataOffset: Int
        public var dataSizeInHeader: Int
        public var riffSizeInHeader: Int
        public var fileSize: Int

        /// Bytes of sample data actually present, whole frames only.
        public var dataSizeOnDisk: Int {
            let available = max(0, fileSize - dataOffset)
            return blockAlign > 0 ? available - available % blockAlign : available
        }

        public var duration: Double {
            let bytesPerSecond = sampleRate * blockAlign
            guard bytesPerSecond > 0 else { return 0 }
            return Double(min(dataSizeInHeader, dataSizeOnDisk)) / Double(bytesPerSecond)
        }

        public var needsRepair: Bool {
            dataSizeInHeader != dataSizeOnDisk || riffSizeInHeader != fileSize - 8
        }
    }

    public enum Error: Swift.Error, Equatable { case notWav, noFormat, noData }

    public static func info(at url: URL) throws -> Info {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        let header = try handle.read(upToCount: 64 * 1024) ?? Data()
        return try info(header: header, fileSize: fileSize)
    }

    /// Parses the chunk list from the first bytes of a file.
    public static func info(header: Data, fileSize: Int) throws -> Info {
        let bytes = [UInt8](header)
        func u32(_ at: Int) -> Int {
            guard at + 4 <= bytes.count else { return 0 }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        func u16(_ at: Int) -> Int {
            guard at + 2 <= bytes.count else { return 0 }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func tag(_ at: Int) -> String {
            guard at + 4 <= bytes.count else { return "" }
            return String(decoding: bytes[at..<at + 4], as: UTF8.self)
        }
        guard tag(0) == "RIFF", tag(8) == "WAVE" else { throw Error.notWav }
        var offset = 12
        var format: (channels: Int, rate: Int, bits: Int, align: Int)?
        while offset + 8 <= bytes.count {
            let id = tag(offset)
            let size = u32(offset + 4)
            if id == "fmt " {
                format = (u16(offset + 10), u32(offset + 12), u16(offset + 22), u16(offset + 20))
            } else if id == "data" {
                guard let format else { throw Error.noFormat }
                return Info(channels: format.channels, sampleRate: format.rate, bitsPerSample: format.bits,
                            blockAlign: format.align, dataOffset: offset + 8, dataSizeInHeader: size,
                            riffSizeInHeader: u32(4), fileSize: fileSize)
            }
            offset += 8 + size + (size % 2)
        }
        throw format == nil ? Error.noFormat : Error.noData
    }

    public static func duration(of url: URL) -> Double? {
        (try? info(at: url))?.duration
    }

    /// Rewrites the RIFF and data chunk sizes to match the file on disk.
    /// Returns true if the file was changed.
    @discardableResult
    public static func repairHeader(at url: URL) throws -> Bool {
        let info = try info(at: url)
        guard info.needsRepair else { return false }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 4)
        handle.write(le32(info.fileSize - 8))
        try handle.seek(toOffset: UInt64(info.dataOffset - 4))
        handle.write(le32(info.dataSizeOnDisk))
        return true
    }

    static func le32(_ value: Int) -> Data {
        var v = UInt32(clamping: value).littleEndian
        return Data(bytes: &v, count: 4)
    }

    /// A canonical 44-byte PCM WAV header; used by tests and by silence-only files.
    public static func header(sampleRate: Int, channels: Int, bitsPerSample: Int, dataSize: Int) -> Data {
        let align = channels * bitsPerSample / 8
        var d = Data("RIFF".utf8)
        d += le32(36 + dataSize)
        d += Data("WAVEfmt ".utf8)
        d += le32(16)
        d += Data([1, 0, UInt8(channels), 0])
        d += le32(sampleRate)
        d += le32(sampleRate * align)
        d += Data([UInt8(align), 0, UInt8(bitsPerSample), 0])
        d += Data("data".utf8)
        d += le32(dataSize)
        return d
    }
}

extension WavFile {
    /// Largest absolute sample of a 16-bit PCM WAV, 0...1. Used to skip segments that are
    /// pure padding: Whisper tends to invent text ("Thank you.") for silence.
    public static func peak(of url: URL) throws -> Double {
        let info = try info(at: url)
        guard info.bitsPerSample == 16 else { return 1 }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(info.dataOffset))
        var remaining = min(info.dataSizeInHeader, info.dataSizeOnDisk)
        var peak: Int32 = 0
        while remaining > 0, let chunk = try handle.read(upToCount: min(remaining, 1 << 20)), !chunk.isEmpty {
            chunk.withUnsafeBytes { raw in
                for sample in raw.bindMemory(to: Int16.self) {
                    peak = max(peak, abs(Int32(Int16(littleEndian: sample))))
                }
            }
            remaining -= chunk.count
        }
        return Double(peak) / 32768
    }
}
