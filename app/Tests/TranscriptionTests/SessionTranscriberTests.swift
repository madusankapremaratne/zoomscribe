import XCTest
@testable import Transcription
import ZoomScribeCore

/// Engine that returns one segment per non-silent file, at 1-2 s into the file.
struct FakeEngine: SpeechEngine {
    let modelName = "fake"
    func transcribe(file: URL, prompt: String?, language: String) async throws -> [TranscriptSegment] {
        if file.deletingLastPathComponent().lastPathComponent == "mic" {
            return [TranscriptSegment(start: 2.2, end: 2.8, text: " Yes, agreed", words: [Word(" Yes,", start: 2.2, end: 2.4), Word(" agreed", start: 2.4, end: 2.8)])]
        }
        return [TranscriptSegment(start: 1, end: 2, text: " Others said \(file.lastPathComponent) prompt=\(prompt ?? "none")",
                                  words: [Word(" Others", start: 1, end: 1.5, probability: 0.9)])]
    }
}

final class SessionTranscriberTests: XCTestCase {
    var home: URL!
    var store: SessionStore!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = SessionStore(paths: ZoomScribePaths(home: home))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    func writeWav(_ url: URL, seconds: Int, loud: Bool) throws {
        var samples = [Int16](repeating: 0, count: 16_000 * seconds)
        if loud { for i in stride(from: 0, to: samples.count, by: 7) { samples[i] = 8000 } }
        let data = samples.withUnsafeBytes { Data($0) }
        try (WavFile.header(sampleRate: 16_000, channels: 1, bitsPerSample: 16, dataSize: data.count) + data).write(to: url)
    }

    func testOffsetsMergeSkipSilenceAndWriteOutputs() async throws {
        let session = try store.create()
        try writeWav(session.folder.appendingPathComponent("seg_000.wav"), seconds: 3, loud: true)
        try writeWav(session.folder.appendingPathComponent("seg_001.wav"), seconds: 3, loud: true)
        try writeWav(session.folder.appendingPathComponent("mic/seg_000.wav"), seconds: 3, loud: false)  // silent: skipped
        try writeWav(session.folder.appendingPathComponent("mic/seg_001.wav"), seconds: 3, loud: true)

        let transcriber = SessionTranscriber(engine: FakeEngine(), store: store)
        let options = TranscriptionOptions(topic: "Standup", vocabulary: ["COINE"])
        let transcript = try await transcriber.run(session, options: options)

        XCTAssertEqual(transcript.segments.map(\.start), [1, 4, 5.2])
        XCTAssertEqual(transcript.segments.map(\.speaker), [.others, .others, .me])
        XCTAssertEqual(transcript.segments[1].words.first?.start, 4)
        XCTAssertTrue(transcript.segments[0].text.contains("prompt=Standup. Names and terms: COINE."))

        let saved = try XCTUnwrap(store.load(folder: session.folder))
        XCTAssertEqual(saved.metadata.state, .transcribed)
        XCTAssertEqual(saved.metadata.model, "fake")
        for url in [saved.transcriptJSON, saved.transcriptMarkdown, saved.transcriptSRT, saved.transcriptText] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        let md = try String(contentsOf: saved.transcriptMarkdown, encoding: .utf8)
        XCTAssertTrue(md.contains("**[00:00:05] Me:** Yes, agreed"), md)
    }

    func testStripsDialogueDash() {
        XCTAssertEqual(WhisperEngine.stripDialogueDash(" - Were you a reader?"), " Were you a reader?")
        XCTAssertEqual(WhisperEngine.stripDialogueDash(" -"), " -")
        XCTAssertEqual(WhisperEngine.stripDialogueDash(" well - maybe"), " well - maybe")
    }

    func testStripsSpecialTokens() {
        XCTAssertEqual(WhisperEngine.stripSpecialTokens("<|startoftranscript|> Hello<|endoftext|>"), " Hello")
    }
}
