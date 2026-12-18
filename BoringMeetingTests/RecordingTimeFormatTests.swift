import XCTest
@testable import BoringMeeting

/// Recording time formatting.
final class RecordingTimeFormatTests: XCTestCase {

    private func f(_ t: TimeInterval) -> String { RecordingTimeFormat.mainTimer(t) }

    func testBelowOneHour() {
        XCTAssertEqual(f(0), "00:00")
        XCTAssertEqual(f(59.9), "00:59")
        XCTAssertEqual(f(61), "01:01")
        XCTAssertEqual(f(3599), "59:59")
        XCTAssertEqual(f(3599.99), "59:59")
    }

    func testFromOneHour() {
        XCTAssertEqual(f(3600), "1:00:00")
        XCTAssertEqual(f(3661), "1:01:01")
        XCTAssertEqual(f(35999), "9:59:59")
        XCTAssertEqual(f(36000), "10:00:00")
        XCTAssertEqual(f(359_999), "99:59:59")
    }

    func testCapBeyondNinetyNineHours() {
        XCTAssertEqual(f(359_999.9), "99:59:59")
        XCTAssertEqual(f(360_000), "99:59:59")
        XCTAssertEqual(f(1e9), "99:59:59")
        XCTAssertEqual(f(.greatestFiniteMagnitude), "99:59:59")
    }

    func testInvalidInput() {
        XCTAssertEqual(f(-5), "00:00")
        XCTAssertEqual(f(-0.5), "00:00")
        XCTAssertEqual(f(.nan), "00:00")
        XCTAssertEqual(f(.infinity), "00:00")
        XCTAssertEqual(f(-.infinity), "00:00")
        XCTAssertEqual(f(-.greatestFiniteMagnitude), "00:00")
    }

    func testRepeatedCallsAreStable() {
        XCTAssertEqual(f(3600), f(3600))
        XCTAssertEqual(f(754), "12:34")
    }

    func testFractionBoundaries() {
        XCTAssertEqual(f(59 * 60 + 59.5), "59:59")
        XCTAssertEqual(f(3599.9999999), "59:59")
        XCTAssertEqual(f(359_999.5), "99:59:59")
        XCTAssertEqual(f(0.4), "00:00")
        XCTAssertEqual(f(.leastNonzeroMagnitude), "00:00")
    }

    func testMaxSecondsCapBoundary() {
        XCTAssertEqual(RecordingTimeFormat.maxSeconds, 359_999)
        XCTAssertEqual(RecordingTimeFormat.mainTimer(RecordingTimeFormat.maxSeconds), "99:59:59")
        XCTAssertEqual(RecordingTimeFormat.mainTimer(RecordingTimeFormat.maxSeconds - 1), "99:59:58")
        XCTAssertEqual(RecordingTimeFormat.mainTimer(RecordingTimeFormat.maxSeconds + 1), "99:59:59")
        XCTAssertEqual(CompactRecorderState.formatElapsed(RecordingTimeFormat.maxSeconds), "99:59:59")
        XCTAssertEqual(CompactRecorderState.formatElapsed(RecordingTimeFormat.maxSeconds - 1), "99:59:58")
        XCTAssertEqual(CompactRecorderState.formatElapsed(RecordingTimeFormat.maxSeconds + 1), "99:59:59")
        XCTAssertEqual(CompactRecorderState.formatElapsed(1e15), "99:59:59")
    }
}
