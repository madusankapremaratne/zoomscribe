import XCTest
@testable import AudioCapture

final class MeetingDetectorTests: XCTestCase {
    func testDebouncesStartAndEnd() {
        let detector = MeetingDetector(startAfter: 4, endAfter: 20)
        var changes: [Bool] = []
        detector.onChange = { changes.append($0) }
        let t0 = Date()
        detector.update(playing: true, now: t0)
        detector.update(playing: true, now: t0 + 2)
        XCTAssertEqual(changes, [], "a short sound is not a meeting")
        detector.update(playing: true, now: t0 + 4)
        XCTAssertEqual(changes, [true])
        detector.update(playing: false, now: t0 + 10)
        detector.update(playing: true, now: t0 + 25)      // audio came back before 20 s
        detector.update(playing: false, now: t0 + 30)
        detector.update(playing: false, now: t0 + 49)
        XCTAssertEqual(changes, [true])
        detector.update(playing: false, now: t0 + 50)
        XCTAssertEqual(changes, [true, false])
    }

    func testDBFS() {
        XCTAssertEqual(dBFS(1), 0, accuracy: 0.0001)
        XCTAssertEqual(dBFS(0.5), -6.0206, accuracy: 0.001)
        XCTAssertEqual(dBFS(0), -.infinity)
    }
}
