import XCTest
@testable import ZoomScribeCore

final class WavFileTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testReadsDurationOfValidFile() throws {
        let url = dir.appendingPathComponent("ok.wav")
        let samples = Data(count: 32_000)   // 1 s of 16 kHz mono 16-bit
        try (WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: samples.count) + samples).write(to: url)
        let info = try WavFile.info(at: url)
        XCTAssertEqual(info.sampleRate, 16_000)
        XCTAssertEqual(info.duration, 1.0, accuracy: 0.0001)
        XCTAssertFalse(info.needsRepair)
        XCTAssertFalse(try WavFile.repairHeader(at: url))
    }

    func testRepairsHeaderLeftByCrash() throws {
        let url = dir.appendingPathComponent("crashed.wav")
        let samples = Data(count: 48_001)   // 1.5 s plus a torn half frame
        try (WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: 0) + samples).write(to: url)
        XCTAssertEqual(WavFile.duration(of: url), 0)
        XCTAssertTrue(try WavFile.repairHeader(at: url))
        let info = try WavFile.info(at: url)
        XCTAssertEqual(info.dataSizeInHeader, 48_000)
        XCTAssertEqual(info.riffSizeInHeader, info.fileSize - 8)
        XCTAssertEqual(info.duration, 1.5, accuracy: 0.0001)
    }

    func testSkipsExtraChunksBeforeData() throws {
        var data = Data("RIFF".utf8) + WavFile.le32(0) + Data("WAVE".utf8)
        let fmt = WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: 4)
        data += fmt[12..<36]                                    // fmt chunk
        data += Data("FLLR".utf8) + WavFile.le32(3) + Data([0, 0, 0, 0])   // odd size, padded
        data += Data("data".utf8) + WavFile.le32(4) + Data([1, 2, 3, 4])
        let info = try WavFile.info(header: data, fileSize: data.count)
        XCTAssertEqual(info.dataOffset, data.count - 4)
        XCTAssertEqual(info.dataSizeOnDisk, 4)
    }

    func testRejectsNonWav() {
        XCTAssertThrowsError(try WavFile.info(header: Data("hello world, not a wav".utf8), fileSize: 22))
    }
}

final class SessionStoreTests: XCTestCase {
    var home: URL!
    var store: SessionStore!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = SessionStore(paths: ZoomScribePaths(home: home))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testCreateUsesCLINamingAndAvoidsCollisions() throws {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute) = (2026, 12, 14, 9, 5)
        let date = Calendar.current.date(from: parts)!
        let a = try store.create(at: date)
        let b = try store.create(at: date)
        XCTAssertEqual(a.id, "20261214-0905")
        XCTAssertEqual(b.id, "20261214-0905-2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.folder.appendingPathComponent("mic").path))
        XCTAssertEqual(store.load(folder: a.folder)?.metadata.state, .recording)
    }

    func testRecoverInterruptedRepairsAndMarks() throws {
        var session = try store.create()
        let seg = session.folder.appendingPathComponent("seg_000.wav")
        try (WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: 0) + Data(count: 64_000)).write(to: seg)
        let active = try store.create(at: Date().addingTimeInterval(120))

        let recovered = store.recoverInterrupted(except: active.id)
        XCTAssertEqual(recovered.map(\.id), [session.id])
        session = store.load(folder: session.folder)!
        XCTAssertEqual(session.metadata.state, .interrupted)
        XCTAssertEqual(session.metadata.durationSeconds, 2.0, accuracy: 0.001)
        XCTAssertEqual(store.load(folder: active.folder)?.metadata.state, .recording)
    }

    func testLoadsLegacyCLISessionWithoutMetadata() throws {
        let folder = store.paths.sessions.appendingPathComponent("20260101-1200")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: 32_000) + Data(count: 32_000))
            .write(to: folder.appendingPathComponent("seg_000.wav"))
        let session = try XCTUnwrap(store.all().first)
        XCTAssertEqual(session.id, "20260101-1200")
        XCTAssertEqual(session.metadata.tracks, [.others])
        XCTAssertEqual(session.metadata.durationSeconds, 1.0, accuracy: 0.001)
    }
}

final class WavPeakTests: XCTestCase {
    func testPeak() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var samples = [Int16](repeating: 0, count: 1600)
        samples[800] = -16384
        let data = samples.withUnsafeBytes { Data($0) }
        try (WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: data.count) + data).write(to: url)
        XCTAssertEqual(try WavFile.peak(of: url), 0.5, accuracy: 0.0001)
    }
}
