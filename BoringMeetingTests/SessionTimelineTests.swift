import XCTest
@testable import BoringMeeting

/// SessionTimeline.leadFrames (spec 3.5): frames of silence before the first buffer of a late source.
final class SessionTimelineTests: XCTestCase {
    private let rate = 48_000.0

    private func lead(start: Double = 100, first: Double? = 140, attached: Double = 140,
                      rate: Double = 48_000, cap: Double? = nil) -> Int64 {
        if let cap {
            return SessionTimeline.leadFrames(sessionStart: start, firstBuffer: first, attachedAt: attached, sampleRate: rate, cap: cap)
        }
        return SessionTimeline.leadFrames(sessionStart: start, firstBuffer: first, attachedAt: attached, sampleRate: rate)
    }

    private func assertAbout(_ n: Int64, _ expected: Double, tol: Int64 = 2, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(abs(n - Int64(expected)), tol, "frames \(n) vs \(expected)", file: file, line: line)
    }

    func testConstants() {
        XCTAssertEqual(SessionTimeline.maxLateFill, 24 * 3600)
    }

    func testLeadFromFirstBuffer() {
        assertAbout(lead(first: 140, attached: 0), 40 * rate)
    }

    func testFirstBufferWinsOverAttachedAt() {
        assertAbout(lead(first: 120, attached: 150), 20 * rate)
    }

    func testFallbackToAttachedAtWhenFirstBufferNil() {
        assertAbout(lead(first: nil, attached: 130), 30 * rate)
    }

    func testFallbackToAttachedAtWhenFirstBufferNonFinite() {
        assertAbout(lead(first: .nan, attached: 130), 30 * rate)
        assertAbout(lead(first: .infinity, attached: 130), 30 * rate)
        assertAbout(lead(first: -.infinity, attached: 130), 30 * rate)
    }

    func testFallbackToAttachedAtWhenFirstBufferBeforeSessionStart() {
        assertAbout(lead(start: 100, first: 99, attached: 130), 30 * rate)
    }

    func testFirstBufferEqualToSessionStartIsUsed() {
        // lead 0 -> 0; and it must not fall back to attachedAt (which would give 30 s).
        XCTAssertEqual(lead(start: 100, first: 100, attached: 130), 0)
    }

    func testLeadAtOrBelowThresholdIsZero() {
        XCTAssertEqual(lead(start: 100, first: 100.1, attached: 100.1), 0)
        XCTAssertEqual(lead(start: 100, first: 100 + GapFiller.threshold, attached: 0), 0)
        XCTAssertEqual(lead(start: 0, first: nil, attached: GapFiller.threshold), 0)
    }

    func testLeadJustAboveThresholdIsFilled() {
        let n = lead(start: 100, first: 100.3, attached: 100.3)
        assertAbout(n, 0.3 * rate, tol: 4)
        XCTAssertGreaterThan(n, 0)
    }

    func testLeadBeyondExplicitCapIsZero() {
        XCTAssertEqual(lead(start: 0, first: 100, attached: 100, cap: 50), 0)
        assertAbout(lead(start: 0, first: 40, attached: 40, cap: 50), 40 * rate)
    }

    func testDefaultCapIs24Hours() {
        XCTAssertEqual(lead(start: 0, first: 24 * 3600 + 60, attached: 0), 0)
        XCTAssertEqual(lead(start: 0, first: nil, attached: 48 * 3600), 0)
        let justInside = lead(start: 0, first: 24 * 3600 - 60, attached: 0)
        assertAbout(justInside, (24 * 3600 - 60) * rate, tol: 4)
    }

    func testInvalidSampleRateIsZero() {
        XCTAssertEqual(lead(rate: 0), 0)
        XCTAssertEqual(lead(rate: -48_000), 0)
        XCTAssertEqual(lead(rate: .nan), 0)
        XCTAssertEqual(lead(rate: .infinity), 0)
    }

    func testSampleRateScaling() {
        assertAbout(lead(first: 110, attached: 110, rate: 16_000), 10 * 16_000)
        assertAbout(lead(first: 110, attached: 110, rate: 44_100), 10 * 44_100)
        assertAbout(lead(first: 110, attached: 110, rate: 48_000), 10 * 48_000)
    }

    func testInvalidTimesAreZero() {
        XCTAssertEqual(lead(start: .nan, first: 140, attached: 140), 0)
        XCTAssertEqual(lead(start: -5, first: 140, attached: 140), 0)
        XCTAssertEqual(lead(start: 100, first: nil, attached: .nan), 0)
        XCTAssertEqual(lead(start: 100, first: nil, attached: -1), 0)
        XCTAssertEqual(lead(start: 100, first: nil, attached: .infinity), 0)
        XCTAssertEqual(lead(start: .infinity, first: 140, attached: 140), 0)
    }

    func testAttachedBeforeSessionStartIsZero() {
        XCTAssertEqual(lead(start: 100, first: nil, attached: 90), 0)
    }

    func testRepeatedCallsAreIdempotent() {
        XCTAssertEqual(lead(), lead())
    }
}
