import XCTest
@testable import ZoomScribeCore

final class EditingTests: XCTestCase {
    func testSetEditAndClear() {
        let seg = TranscriptSegment(start: 0, end: 2, text: " Hello Stephen",
                                    words: [Word(" Hello"), Word(" Stephen", probability: 0.2)])
        var t = Transcript(segments: [seg], model: "m")
        XCTAssertEqual(t.flaggedSegmentIDs(), [seg.id])
        t.setEdit("Hello Steven", for: seg.id)
        XCTAssertEqual(t.segments[0].editedText, "Hello Steven")
        XCTAssertEqual(t.flaggedSegmentIDs(), [])
        t.setEdit("Hello Stephen", for: seg.id)   // same as original: no edit
        XCTAssertNil(t.segments[0].editedText)
        t.setEdit("x", for: seg.id)
        t.setEdit("  ", for: seg.id)
        XCTAssertNil(t.segments[0].editedText)
    }

    func testSegmentAtTime() {
        let a = TranscriptSegment(start: 0, end: 2, text: "a"), b = TranscriptSegment(start: 2, end: 5, text: "b")
        let t = Transcript(segments: [a, b], model: "m")
        XCTAssertEqual(t.segment(at: 1)?.text, "a")
        XCTAssertEqual(t.segment(at: 2.5)?.text, "b")
        XCTAssertNil(t.segment(at: 9))
    }

    func testAddCorrectionKeepsCommentsAndReplaces() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tsv")
        defer { try? FileManager.default.removeItem(at: url) }
        try "# mine\nAyers\tEyers\nCoin E\tCOIN\n".write(to: url, atomically: true, encoding: .utf8)
        try Corrections.add(Correction("coin e", "COINE"), to: url)
        try Corrections.add(Correction("O off", "OAuth"), to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# mine\nAyers\tEyers\ncoin e\tCOINE\nO off\tOAuth\n")
    }

    func testSearch() {
        XCTAssertTrue(TranscriptSearch.matches("budget friday", in: "The Budget is due on Friday"))
        XCTAssertFalse(TranscriptSearch.matches("budget monday", in: "The Budget is due on Friday"))
        XCTAssertTrue(TranscriptSearch.matches("cafe", in: "Meet at the Café"))
        XCTAssertEqual(TranscriptSearch.snippet("due", in: "The budget is due on Friday", radius: 4), "…is due on…")
    }
}
