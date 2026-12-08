import XCTest
@testable import BoringMeeting

/// LateAttachPolicy reducer (spec 3.3). Pure: time injected, no sleeps.
///
/// Assumed API: `init(startAbsent:)`, `sourceLost(now:retry:)`, `deviceEvent(now:)`, `deadlineReached(now:)`,
/// `tryFinished(success:now:)`, `stop()`, `isTrying`, `state`, `Action` (none, schedule(at:), tryNow, stopStartedCapture),
/// statics `backoff`, `steadyInterval`, `settle`, `stableAfter`.
final class LateAttachPolicyTests: XCTestCase {
    private typealias P = LateAttachPolicy

    private func scheduledTime(_ a: P.Action, file: StaticString = #filePath, line: UInt = #line) -> TimeInterval? {
        guard case .schedule(let t) = a else {
            XCTFail("expected schedule, got \(a)", file: file, line: line)
            return nil
        }
        return t
    }

    /// Absent policy driven to "trying" (first try, attempt 0) at `now`.
    private func trying(at now: TimeInterval = 0.5) -> P {
        var p = P(startAbsent: true)
        XCTAssertEqual(p.deadlineReached(now: now), .tryNow)
        return p
    }

    // MARK: constants

    func testConstants() {
        XCTAssertEqual(P.backoff, [2, 5, 10])
        XCTAssertEqual(P.steadyInterval, 15)
        XCTAssertEqual(P.settle, 0.5)
        XCTAssertEqual(P.stableAfter, 10)
    }

    // MARK: init

    func testInitAttachedIsAttachedAndNeverTries() {
        var p = P(startAbsent: false)
        XCTAssertEqual(p.state, .attached)
        XCTAssertFalse(p.isTrying)
        XCTAssertEqual(p.deadlineReached(now: 1000), .none)
        XCTAssertEqual(p.deviceEvent(now: 1000), .none)
    }

    func testInitAbsentWaitsForFirstTryAfterSettle() {
        var p = P(startAbsent: true)
        guard case .waiting(let until, let attempt) = p.state else { return XCTFail("expected waiting, got \(p.state)") }
        XCTAssertEqual(attempt, 0)
        XCTAssertEqual(until, P.settle, accuracy: 0.0001, "init has no clock: assumed relative to time 0")
        XCTAssertFalse(p.isTrying)
        XCTAssertEqual(p.deadlineReached(now: 0.4), .none, "not due yet")
        XCTAssertFalse(p.isTrying)
        XCTAssertEqual(p.deadlineReached(now: 0.5), .tryNow)
        XCTAssertTrue(p.isTrying)
    }

    // MARK: tries and backoff

    func testNeverTwoTriesAtOnce() {
        var p = trying()
        XCTAssertTrue(p.isTrying)
        XCTAssertEqual(p.deadlineReached(now: 0.6), .none)
        XCTAssertEqual(p.deadlineReached(now: 100), .none)
        XCTAssertTrue(p.isTrying)
    }

    func testBackoffSequenceThenSteady() {
        var p = trying(at: 0.5)
        var now = 0.5
        for step in [2.0, 5.0, 10.0, 15.0, 15.0, 15.0] {
            let a = p.tryFinished(success: false, now: now)
            XCTAssertEqual(a, .schedule(at: now + step))
            XCTAssertFalse(p.isTrying)
            XCTAssertEqual(p.deadlineReached(now: now + step - 0.1), .none)
            now += step
            XCTAssertEqual(p.deadlineReached(now: now), .tryNow)
            XCTAssertTrue(p.isTrying)
        }
    }

    func testTrySuccessMeansAttached() {
        var p = trying()
        XCTAssertEqual(p.tryFinished(success: true, now: 1), .none)
        XCTAssertEqual(p.state, .attached)
        XCTAssertFalse(p.isTrying)
        XCTAssertEqual(p.deadlineReached(now: 100), .none)
    }

    func testSourceLostAfterAttachedWaits() {
        var p = P(startAbsent: false)
        let a = p.sourceLost(now: 50, retry: true)
        guard let t = scheduledTime(a) else { return }
        XCTAssertGreaterThanOrEqual(t, 50)
        guard case .waiting = p.state else { return XCTFail("expected waiting, got \(p.state)") }
        XCTAssertEqual(p.deadlineReached(now: t), .tryNow)
        XCTAssertTrue(p.isTrying)
    }

    func testNeverGivesUpAfterManyFailures() {
        var p = trying(at: 0.5)
        var now = 0.5
        for _ in 0..<200 {
            let a = p.tryFinished(success: false, now: now)
            guard let t = scheduledTime(a) else { return }
            XCTAssertLessThanOrEqual(t - now, P.steadyInterval)
            now = t
            XCTAssertEqual(p.deadlineReached(now: now), .tryNow)
        }
    }

    // MARK: retry false

    func testRetryFalseDisablesAndNeverTries() {
        var p = P(startAbsent: false)
        XCTAssertEqual(p.sourceLost(now: 10, retry: false), .none)
        XCTAssertEqual(p.state, .disabled)
        XCTAssertEqual(p.deadlineReached(now: 10), .none)
        XCTAssertEqual(p.deadlineReached(now: 10_000), .none)
        XCTAssertEqual(p.deviceEvent(now: 20), .none)
        XCTAssertEqual(p.deadlineReached(now: 10_000), .none)
        XCTAssertFalse(p.isTrying)
        XCTAssertEqual(p.state, .disabled)
    }

    func testRetryFalseWhileWaitingCancelsSchedule() {
        var p = P(startAbsent: true)
        XCTAssertEqual(p.sourceLost(now: 0.1, retry: false), .none)
        XCTAssertEqual(p.deadlineReached(now: 5), .none)
        XCTAssertFalse(p.isTrying)
    }

    func testTryFinishedSuccessAfterDisableStopsStartedCapture() {
        // Assumption from the spec comment ("a try finished after stop()/disable").
        var p = trying()
        XCTAssertEqual(p.sourceLost(now: 0.6, retry: false), .none)
        XCTAssertEqual(p.tryFinished(success: true, now: 0.7), .stopStartedCapture)
        XCTAssertEqual(p.deadlineReached(now: 100), .none)
    }

    // MARK: device events

    func testDeviceEventWhileWaitingIsDebounced() {
        var p = P(startAbsent: true)
        _ = p.deadlineReached(now: 0.5)
        _ = p.tryFinished(success: false, now: 0.5) // next due at 2.5
        XCTAssertEqual(p.deviceEvent(now: 1.0), .schedule(at: 1.0 + P.settle))
        XCTAssertEqual(p.deadlineReached(now: 1.4), .none)
        XCTAssertEqual(p.deadlineReached(now: 1.5), .tryNow)
    }

    func testTwoEventsMoveTheDeadline() {
        var p = P(startAbsent: true)
        _ = p.deadlineReached(now: 0.5)
        _ = p.tryFinished(success: false, now: 0.5)
        XCTAssertEqual(p.deviceEvent(now: 1.0), .schedule(at: 1.5))
        XCTAssertEqual(p.deviceEvent(now: 1.2), .schedule(at: 1.7))
        XCTAssertEqual(p.deadlineReached(now: 1.5), .none)
        XCTAssertEqual(p.deadlineReached(now: 1.7), .tryNow)
        XCTAssertEqual(p.deadlineReached(now: 1.8), .none, "no second try")
    }

    func testDeviceEventWhileAttachedIsIgnored() {
        var p = P(startAbsent: false)
        XCTAssertEqual(p.deviceEvent(now: 5), .none)
        XCTAssertEqual(p.state, .attached)
    }

    func testDeviceEventDuringTryDoesNotOverlap() {
        var p = trying()
        XCTAssertEqual(p.deviceEvent(now: 0.7), .none)
        XCTAssertTrue(p.isTrying)
        XCTAssertEqual(p.deadlineReached(now: 5), .none)
    }

    func testDeviceEventDuringTryIsHandledAfterFailedTry() {
        var p = trying()
        _ = p.deviceEvent(now: 0.7)
        let a = p.tryFinished(success: false, now: 1.0)
        // Handled soon (debounced or immediate), not at the 2 s backoff.
        switch a {
        case .tryNow:
            XCTAssertTrue(p.isTrying)
        case .schedule(let t):
            XCTAssertLessThanOrEqual(t, 1.0 + P.settle + 0.0001)
            XCTAssertEqual(p.deadlineReached(now: t), .tryNow)
        default:
            XCTFail("pending event must be handled after the try, got \(a)")
        }
    }

    func testDeviceEventDuringTryWithoutEventUsesBackoff() {
        var p = trying()
        XCTAssertEqual(p.tryFinished(success: false, now: 1.0), .schedule(at: 3.0))
    }

    func testDeviceEventDuringTryIsDroppedAfterSuccess() {
        var p = trying()
        _ = p.deviceEvent(now: 0.7)
        XCTAssertEqual(p.tryFinished(success: true, now: 1.0), .none)
        XCTAssertEqual(p.state, .attached)
        XCTAssertEqual(p.deadlineReached(now: 50), .none)
    }

    // MARK: stop

    func testStopIsTerminalWhileWaiting() {
        var p = P(startAbsent: true)
        XCTAssertEqual(p.stop(), .none)
        XCTAssertEqual(p.state, .stopped)
        XCTAssertEqual(p.deadlineReached(now: 100), .none)
        XCTAssertEqual(p.deviceEvent(now: 100), .none)
        XCTAssertEqual(p.sourceLost(now: 100, retry: true), .none)
        XCTAssertEqual(p.tryFinished(success: false, now: 100), .none)
        XCTAssertEqual(p.stop(), .none, "idempotent")
        XCTAssertEqual(p.state, .stopped)
        XCTAssertFalse(p.isTrying)
    }

    func testStopWhileAttachedIsTerminal() {
        var p = P(startAbsent: false)
        XCTAssertEqual(p.stop(), .none)
        XCTAssertEqual(p.sourceLost(now: 5, retry: true), .none)
        XCTAssertEqual(p.state, .stopped)
    }

    func testTryFinishedSuccessAfterStopStopsStartedCapture() {
        var p = trying()
        XCTAssertEqual(p.stop(), .none)
        XCTAssertEqual(p.tryFinished(success: true, now: 1), .stopStartedCapture)
        XCTAssertEqual(p.state, .stopped)
        XCTAssertEqual(p.deadlineReached(now: 100), .none)
        XCTAssertEqual(p.tryFinished(success: false, now: 2), .none)
    }

    func testTryFinishedFailureAfterStopIsNone() {
        var p = trying()
        _ = p.stop()
        XCTAssertEqual(p.tryFinished(success: false, now: 1), .none)
        XCTAssertEqual(p.state, .stopped)
    }

    // MARK: stable attach / hot loop

    /// Loses the source at `now` and returns the scheduled delay (and drives the try to success).
    private func loseAndReattach(_ p: inout P, lostAt now: TimeInterval) -> TimeInterval? {
        guard let t = scheduledTime(p.sourceLost(now: now, retry: true)) else { return nil }
        XCTAssertEqual(p.deadlineReached(now: t), .tryNow)
        XCTAssertEqual(p.tryFinished(success: true, now: t), .none)
        return t - now
    }

    func testFastAttachDieCycleDoesNotMakeAHotLoop() {
        var p = P(startAbsent: false)
        var now = 100.0
        var delays: [TimeInterval] = []
        for _ in 0..<6 {
            guard let d = loseAndReattach(&p, lostAt: now) else { return }
            delays.append(d)
            now += d + 1 // attached for 1 s only (< stableAfter), then dies again
        }
        for (a, b) in zip(delays, delays.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b, a, "delay must not shrink: \(delays)")
        }
        XCTAssertGreaterThanOrEqual(delays.last ?? 0, P.backoff[0], "\(delays)")
        XCTAssertGreaterThan(delays.last ?? 0, delays.first ?? 0, "backoff must grow in a fast cycle: \(delays)")
    }

    func testStableAttachResetsBackoffIndex() {
        var fresh = P(startAbsent: false)
        guard let firstDelay = scheduledTime(fresh.sourceLost(now: 0, retry: true)) else { return }

        var p = P(startAbsent: false)
        var now = 100.0
        for _ in 0..<4 { // fast cycles push the index up
            guard let d = loseAndReattach(&p, lostAt: now) else { return }
            now += d + 1
        }
        // The last attach has been alive 1 s; make it stable: lose it only after stableAfter + 1.
        now += P.stableAfter
        guard let d = loseAndReattach(&p, lostAt: now) else { return }
        // loseAndReattach attached again at now + d; now the stable one dies at +11 s.
        XCTAssertEqual(d, firstDelay, accuracy: 0.0001, "stable attach must reset the backoff index")
    }

    func testStableAfterBoundaryJustUnderDoesNotReset() {
        var p = P(startAbsent: false)
        var now = 100.0
        var last: TimeInterval = 0
        for _ in 0..<4 {
            guard let d = loseAndReattach(&p, lostAt: now) else { return }
            last = d
            now += d + (P.stableAfter - 1) // 9 s: still not stable
        }
        XCTAssertGreaterThan(last, P.backoff[0], "index must keep growing")
    }

    // MARK: non-finite times

    func testNonFiniteTimesDoNotCrash() {
        for bad in [Double.nan, .infinity, -.infinity] {
            var p = P(startAbsent: true)
            _ = p.deadlineReached(now: bad)
            _ = p.deviceEvent(now: bad)
            _ = p.tryFinished(success: false, now: bad)
            _ = p.sourceLost(now: bad, retry: true)
            _ = p.deadlineReached(now: bad)
            _ = p.tryFinished(success: true, now: bad)
            _ = p.sourceLost(now: bad, retry: false)
            _ = p.stop()

            var q = P(startAbsent: false)
            _ = q.sourceLost(now: bad, retry: true)
            _ = q.deadlineReached(now: 10)
            _ = q.tryFinished(success: true, now: bad)
            _ = q.sourceLost(now: 20, retry: true)
        }
    }

    func testPolicyRemainsUsableAfterNonFiniteDeadline() {
        var p = P(startAbsent: true)
        _ = p.deadlineReached(now: .nan)
        XCTAssertFalse(p.isTrying, "NaN must not count as due")
    }
}
