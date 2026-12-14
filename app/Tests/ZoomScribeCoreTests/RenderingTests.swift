import XCTest
@testable import ZoomScribeCore

/// Ports of tests/test_zoomscribe.py, so the app renders transcripts the same way the CLI does.
final class CorrectionsTests: XCTestCase {
    func testWholeWordCaseInsensitive() {
        let pairs = [Correction("Cranfield", "Cranefield"), Correction("M C P", "MCP")]
        XCTAssertEqual(Corrections.apply("cranfield said M C P works", pairs), "Cranefield said MCP works")
        XCTAssertEqual(Corrections.apply("Cranfields", pairs), "Cranfields")
    }

    func testParseFiles() {
        XCTAssertEqual(Corrections.parse("# c\nAyers\tEyers\nbad line\n"), [Correction("Ayers", "Eyers")])
        XCTAssertEqual(Vocabulary.parse("# v\nCOINE\n\nPORTICO\n"), ["COINE", "PORTICO"])
    }

    func testSerializeRoundTrips() {
        let pairs = [Correction("Postgres SQL", "PostgreSQL"), Correction("O off", "OAuth")]
        XCTAssertEqual(Corrections.parse(Corrections.serialize(pairs)), pairs)
    }

    func testReplacementIsLiteral() {
        XCTAssertEqual(Corrections.apply("cost is five", [Correction("five", "$5 \\1")]), "cost is $5 \\1")
    }

    func testPrompt() {
        XCTAssertNil(Vocabulary.prompt(topic: " ", terms: []))
        XCTAssertEqual(Vocabulary.prompt(topic: "Weekly sync", terms: ["COINE", "OAuth"]),
                       "Weekly sync. Names and terms: COINE, OAuth.")
    }
}

final class RenderingTests: XCTestCase {
    let segs = [
        TranscriptSegment(start: 0, end: 4, text: " Hello Stephen",
                          words: [Word(" Hello", probability: 0.99), Word(" Stephen", probability: 0.95)],
                          avgLogprob: -0.2),
        TranscriptSegment(start: 65.5, end: 70, text: " the Coin E call",
                          words: [Word(" the", probability: 0.9), Word(" Coin", probability: 0.3),
                                  Word(" E", probability: 0.4), Word(" call", probability: 0.8)],
                          avgLogprob: -1.4),
    ]

    func testStamps() {
        XCTAssertEqual(Render.stamp(3725.5), "01:02:05")
        XCTAssertEqual(Render.stamp(3725.5, srt: true), "01:02:05,500")
    }

    func testUncertainWordsMarked() {
        XCTAssertEqual(Render.line(segs[1]).marked, "the Coin[?] E[?] call")
        XCTAssertEqual(Render.line(segs[0]).marked, "Hello Stephen")
    }

    func testCorrectionMatchesUnsureWordsAndClearsTheirMarks() {
        // zoomscribe.py needed the pattern "Coin[?] E[?]"; matching on words fixes that.
        let line = Render.line(segs[1], corrections: [Correction("Coin E", "COINE")])
        XCTAssertEqual(line.marked, "the COINE call")
        XCTAssertEqual(line.plain, "the COINE call")
        XCTAssertFalse(line.hasUnsureWords)
    }

    func testMarkdownFlagsReviewAndAppliesCorrections() {
        let md = Render.markdown(segs, corrections: [Correction("Coin E", "COINE")], title: "T")
        XCTAssertTrue(md.contains("**[00:00:00]** Hello Stephen"))
        XCTAssertTrue(md.contains("## Needs review"))
        // Still flagged: the segment's average log-probability is low.
        XCTAssertTrue(md.components(separatedBy: "## Needs review")[1].contains("[00:01:05] the COINE call"))
    }

    func testSRTNumbering() {
        let srt = Render.srt(segs)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:04,000\nHello Stephen"))
        XCTAssertTrue(srt.contains("\n2\n00:01:05,500"))
        XCTAssertFalse(srt.contains("[?]"))
    }

    func testNothingFlagged() {
        XCTAssertTrue(Render.markdown([segs[0]]).contains("Nothing flagged."))
    }

    func testEditedTextWinsAndIsReviewed() {
        var seg = segs[1]
        seg.editedText = "the COINE call, fixed by hand"
        XCTAssertEqual(Render.line(seg).marked, "the COINE call, fixed by hand")
        XCTAssertFalse(Render.needsReview(seg))
    }

    func testSpeakerLabels() {
        var a = segs[0]; a.speaker = .others
        var b = TranscriptSegment(start: 5, end: 6, text: " Hi there"); b.speaker = .me
        var c = TranscriptSegment(start: 7, end: 8, text: " How are you"); c.speaker = .me
        XCTAssertTrue(Render.markdown([a, b]).contains("**[00:00:05] Me:** Hi there"))
        XCTAssertTrue(Render.srt([a, b]).contains("Others: Hello Stephen"))
        XCTAssertEqual(Render.plainText([a, b, c]),
                       "[00:00:00] Others: Hello Stephen\n\n[00:00:05] Me: Hi there How are you\n")
    }

    func testTranscriptJSONRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let t = Transcript(segments: segs, model: "small.en")
        try t.save(to: url)
        XCTAssertEqual(try Transcript.load(from: url).segments, segs)
    }
}

final class TrackMergerTests: XCTestCase {
    func testInterleavesByTimeAndLabels() {
        let others = [TranscriptSegment(start: 0, end: 2, text: " Good morning"),
                      TranscriptSegment(start: 6, end: 8, text: " Sounds good")]
        let me = [TranscriptSegment(start: 3, end: 5, text: " Morning, shall we start")]
        let merged = TrackMerger.merge(others: others, me: me)
        XCTAssertEqual(merged.map(\.speaker), [.others, .me, .others])
        XCTAssertEqual(merged.map(\.start), [0, 3, 6])
    }

    func testDropsSpeakerEchoOnTheMicTrack() {
        let others = [TranscriptSegment(start: 10, end: 14, text: " The budget is due on Friday")]
        let me = [TranscriptSegment(start: 10.2, end: 14.1, text: " the budget is due Friday"),
                  TranscriptSegment(start: 12, end: 13, text: " Wait, which Friday?")]
        let merged = TrackMerger.merge(others: others, me: me)
        XCTAssertEqual(merged.map(\.text), [" The budget is due on Friday", " Wait, which Friday?"])
    }
}
