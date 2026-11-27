import XCTest
@testable import BoringMeeting

/// S4 of device-change-resilience: SystemRestartPolicy reducer (U21-U25, L8).
/// Pure and deterministic: time is injected, no sleeps, no ScreenCaptureKit.
///
/// API under test (SystemRestartPolicy.swift): `isRestartable(code: Int?)`, `streamStopped(code:now:)`,
/// `sourceStale(now:)`, `deadlineReached(now:)`, `startFinished(success:now:)`, `stop()`, `isRecovering`,
/// `pendingStop`, `state`, `Action` (none, schedule, startNow, giveUp, stopStartedStream).
final class SystemRestartPolicyTests: XCTestCase {

    private typealias P = SystemRestartPolicy
    private let systemStopped = -3821
    private let connectionInterrupted = -3805
    private let userDeclined = -3801
    private let missingEntitlements = -3803

    /// Drives a fresh policy to "starting" (startNow issued) after a stop at `t`. Returns fire time.
    private func startingAfterStop(at t: TimeInterval) -> (P, TimeInterval) {
        var p = P()
        _ = p.streamStopped(code: systemStopped, now: t)
        let fire = t + P.settle
        _ = p.deadlineReached(now: fire)
        return (p, fire)
    }

    // MARK: constants / U24

    func testConstants() {
        XCTAssertEqual(P.settle, 0.5)
        XCTAssertEqual(P.backoff, [1.0, 2.0, 4.0])
    }

    func testIsRestartableCodes() {
        XCTAssertTrue(P.isRestartable(code: systemStopped))
        XCTAssertTrue(P.isRestartable(code: connectionInterrupted))
        XCTAssertTrue(P.isRestartable(code: 424242), "unknown codes are restartable")
        XCTAssertTrue(P.isRestartable(code: 0))
        XCTAssertFalse(P.isRestartable(code: userDeclined))
        XCTAssertFalse(P.isRestartable(code: missingEntitlements))
    }

    // MARK: U21 / L8

    func testInitialNotRecovering() {
        XCTAssertFalse(P().isRecovering)
    }

    func testStopSchedulesThenStartsThenSuccessReturnsToRunning() {
        var p = P()
        XCTAssertEqual(p.streamStopped(code: systemStopped, now: 10), .schedule(at: 10.5))
        XCTAssertTrue(p.isRecovering)
        XCTAssertEqual(p.deadlineReached(now: 10.5), .startNow)
        XCTAssertTrue(p.isRecovering)
        XCTAssertEqual(p.startFinished(success: true, now: 11), .none)
        XCTAssertFalse(p.isRecovering)
    }

    func testTwoStopsWhileWaitingGiveOneStartNow() {
        var p = P()
        _ = p.streamStopped(code: systemStopped, now: 0)
        _ = p.streamStopped(code: connectionInterrupted, now: 0.2)
        XCTAssertEqual(p.deadlineReached(now: 0.5), .none, "deadline moved by the second event")
        XCTAssertEqual(p.deadlineReached(now: 0.7), .startNow)
        XCTAssertEqual(p.deadlineReached(now: 0.8), .none, "no second start")
    }

    func testStaleDeadlineIgnored() {
        var p = P()
        _ = p.streamStopped(code: systemStopped, now: 0)
        XCTAssertEqual(p.deadlineReached(now: 0.1), .none)
        XCTAssertTrue(p.isRecovering)
    }

    func testLateDeadlineAndFinishWhileRunningAreIgnored() {
        var p = P()
        XCTAssertEqual(p.deadlineReached(now: 5), .none)
        XCTAssertEqual(p.startFinished(success: true, now: 5), .none)
        XCTAssertFalse(p.isRecovering)
    }

    // MARK: restartable vs permission (L8)

    func testPermissionDeniedGivesUpImmediately() {
        for code in [userDeclined, missingEntitlements] {
            var p = P()
            XCTAssertEqual(p.streamStopped(code: code, now: 1), .giveUp, "code \(code)")
            XCTAssertFalse(p.isRecovering)
        }
    }

    // MARK: U22 backoff

    func testFailuresFollowBackoffThenGiveUp() {
        var (p, t) = startingAfterStop(at: 0)
        t += 1.5
        XCTAssertEqual(p.startFinished(success: false, now: t), .schedule(at: t + 1.0))
        t += 1.0
        XCTAssertEqual(p.deadlineReached(now: t), .startNow)
        t += 1.5
        XCTAssertEqual(p.startFinished(success: false, now: t), .schedule(at: t + 2.0))
        t += 2.0
        XCTAssertEqual(p.deadlineReached(now: t), .startNow)
        t += 1.5
        XCTAssertEqual(p.startFinished(success: false, now: t), .schedule(at: t + 4.0))
        t += 4.0
        XCTAssertEqual(p.deadlineReached(now: t), .startNow)
        t += 1.5
        XCTAssertEqual(p.startFinished(success: false, now: t), .giveUp)
        XCTAssertFalse(p.isRecovering)
    }

    func testSuccessAfterRetryReturnsToRunning() {
        var (p, t) = startingAfterStop(at: 0)
        t += 1
        _ = p.startFinished(success: false, now: t)
        t += 1
        XCTAssertEqual(p.deadlineReached(now: t), .startNow)
        XCTAssertEqual(p.startFinished(success: true, now: t + 0.5), .none)
        XCTAssertFalse(p.isRecovering)
    }

    func testStopDuringStartingIsCoalescedAndNeverOverlaps() {
        var (p, t) = startingAfterStop(at: 0)
        XCTAssertEqual(p.streamStopped(code: systemStopped, now: t + 0.1), .none)
        XCTAssertEqual(p.deadlineReached(now: t + 5), .none, "no startNow while a start is in flight")
        // After the in-flight start finishes the pending event is not dropped.
        let a = p.startFinished(success: true, now: t + 0.2)
        XCTAssertEqual(a, .schedule(at: t + 0.2 + P.settle))
    }

    /// Property: over deterministic pseudo-random event sequences there are never two startNow
    /// without a startFinished in between, and every startNow leaves the policy recovering.
    func testNeverTwoOverlappingStarts() {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 33
        }
        for _ in 0..<200 {
            var p = P()
            var now: TimeInterval = 0
            var inFlight = false
            for _ in 0..<60 {
                now += Double(next() % 30) / 10.0
                let action: P.Action
                switch next() % 6 {
                case 0: action = p.streamStopped(code: systemStopped, now: now)
                case 1: action = p.sourceStale(now: now)
                case 2, 3: action = p.deadlineReached(now: now)
                case 4:
                    if inFlight {
                        action = p.startFinished(success: next() % 2 == 0, now: now)
                        inFlight = false
                    } else {
                        action = p.startFinished(success: true, now: now)
                    }
                default: action = p.streamStopped(code: connectionInterrupted, now: now)
                }
                if action == .startNow {
                    XCTAssertFalse(inFlight, "overlapping startNow")
                    inFlight = true
                    XCTAssertTrue(p.isRecovering)
                }
                if action == .giveUp { inFlight = false }
            }
        }
    }

    // MARK: U23 stop

    func testStopFromRunningAndWaitingIsTerminal() {
        var running = P()
        _ = running.stop()
        XCTAssertFalse(running.isRecovering)
        XCTAssertEqual(running.streamStopped(code: systemStopped, now: 1), .none)

        var waiting = P()
        _ = waiting.streamStopped(code: systemStopped, now: 0)
        _ = waiting.stop()
        XCTAssertFalse(waiting.isRecovering)
        XCTAssertEqual(waiting.deadlineReached(now: 10), .none, "stale timer after stop")
        XCTAssertEqual(waiting.sourceStale(now: 11), .none)
        XCTAssertEqual(waiting.streamStopped(code: systemStopped, now: 12), .none)
    }

    func testStopDuringStartingStopsTheStartedStreamOnFinish() {
        var (p, t) = startingAfterStop(at: 0)
        _ = p.stop()
        XCTAssertFalse(p.isRecovering)
        XCTAssertEqual(p.startFinished(success: true, now: t + 0.5), .stopStartedStream)
        XCTAssertEqual(p.deadlineReached(now: t + 10), .none)
        XCTAssertEqual(p.streamStopped(code: systemStopped, now: t + 11), .none)
    }

    func testStopDuringStartingFailureDoesNotRetry() {
        var (p, t) = startingAfterStop(at: 0)
        _ = p.stop()
        let a = p.startFinished(success: false, now: t + 0.5)
        XCTAssertNotEqual(a, .startNow)
        XCTAssertNotEqual(a, .giveUp, "no loss report after a user stop")
        if case .schedule = a { XCTFail("no reschedule after stop") }
    }

    func testStopIsIdempotent() {
        var p = P()
        _ = p.stop()
        _ = p.stop()
        XCTAssertEqual(p.streamStopped(code: systemStopped, now: 1), .none)
    }

    // MARK: U25 stale

    func testStaleWhileRunningStartsRestartAndWhileRecoveringDoesNothing() {
        var p = P()
        XCTAssertEqual(p.sourceStale(now: 100), .schedule(at: 100.5))
        XCTAssertTrue(p.isRecovering)
        XCTAssertEqual(p.sourceStale(now: 101), .none)
        XCTAssertEqual(p.deadlineReached(now: 100.5), .startNow)
        XCTAssertEqual(p.sourceStale(now: 102), .none)
    }

    func testStaleIsRestartableNotFatal() {
        var p = P()
        XCTAssertNotEqual(p.sourceStale(now: 0), .giveUp)
    }

    // MARK: review follow-ups

    func testIsRestartableFullTable() {
        XCTAssertFalse(P.isRestartable(code: -3817), "UserStopped")
        XCTAssertFalse(P.isRestartable(code: -3801))
        XCTAssertFalse(P.isRestartable(code: -3803))
        XCTAssertTrue(P.isRestartable(code: nil))
        XCTAssertTrue(P.isRestartable(code: -3821))
        XCTAssertTrue(P.isRestartable(code: -3805))
        XCTAssertTrue(P.isRestartable(code: -1))
        XCTAssertTrue(P.isRestartable(code: Int.max))
    }

    func testNilCodeStopIsRestartable() {
        var p = P()
        XCTAssertEqual(p.streamStopped(code: nil, now: 0), .schedule(at: 0.5))
    }

    func testNonRestartableInWaitingGivesUpAndIsTerminal() {
        var p = P()
        _ = p.streamStopped(code: -3821, now: 0)
        XCTAssertEqual(p.streamStopped(code: -3817, now: 0.1), .giveUp)
        XCTAssertEqual(p.state, .stopped)
        XCTAssertFalse(p.isRecovering)
        XCTAssertFalse(p.pendingStop)
        XCTAssertEqual(p.deadlineReached(now: 10), .none, "old timer must not start anything")
        XCTAssertEqual(p.streamStopped(code: -3821, now: 11), .none, "giveUp is reported only once")
    }

    func testNonRestartableInStartingGivesUpWithPendingStop() {
        var (p, t) = startingAfterStop(at: 0)
        XCTAssertEqual(p.streamStopped(code: -3801, now: t + 0.1), .giveUp)
        XCTAssertEqual(p.state, .stopped)
        XCTAssertTrue(p.pendingStop)
        XCTAssertFalse(p.isRecovering)
        // The in-flight start finishing later must stop the new stream, not report again.
        XCTAssertEqual(p.startFinished(success: true, now: t + 0.5), .stopStartedStream)
        XCTAssertFalse(p.pendingStop)
        XCTAssertEqual(p.startFinished(success: true, now: t + 0.6), .none, "pendingStop is consumed once")
    }

    func testPendingStopAfterGiveUpFailedStartDoesNothing() {
        var (p, t) = startingAfterStop(at: 0)
        XCTAssertEqual(p.streamStopped(code: -3803, now: t + 0.1), .giveUp)
        XCTAssertEqual(p.startFinished(success: false, now: t + 0.5), .none)
        XCTAssertFalse(p.pendingStop)
    }

    func testPendingStopSetByUserStopDuringStarting() {
        var (p, _) = startingAfterStop(at: 0)
        p.stop()
        XCTAssertTrue(p.pendingStop)
    }

    func testPendingStopNotSetWhenNoStartInFlight() {
        var p = P()
        _ = p.streamStopped(code: -3821, now: 0)
        p.stop()
        XCTAssertFalse(p.pendingStop)
        XCTAssertEqual(p.startFinished(success: true, now: 1), .none)
    }

    /// Stream stopped while an attempt is in flight (restartable code): remembered, no overlapping start.
    /// If the attempt itself then fails it follows the normal backoff (counts as the failed attempt).
    func testStopDuringStartingThenAttemptFailureFollowsBackoff() {
        var (p, t) = startingAfterStop(at: 0)
        XCTAssertEqual(p.streamStopped(code: -3821, now: t + 0.1), .none)
        XCTAssertEqual(p.startFinished(success: false, now: t + 1), .schedule(at: t + 1 + 1.0))
        XCTAssertEqual(p.state, .waiting(until: t + 2, attempt: 1))
    }

    /// Stream stopped during the attempt and the attempt "succeeded" (first buffer seen): the new stream is
    /// not trusted, a fresh cycle starts after settle with attempt counter reset.
    func testStopDuringStartingThenSuccessSchedulesFreshCycle() {
        var (p, t) = startingAfterStop(at: 0)
        _ = p.streamStopped(code: -3805, now: t + 0.1)
        XCTAssertEqual(p.startFinished(success: true, now: t + 0.2), .schedule(at: t + 0.7))
        XCTAssertEqual(p.state, .waiting(until: t + 0.7, attempt: 0))
        XCTAssertEqual(p.deadlineReached(now: t + 0.7), .startNow)
    }

    func testEventDuringStartIsClearedForNextAttempt() {
        var (p, t) = startingAfterStop(at: 0)
        _ = p.streamStopped(code: -3821, now: t + 0.1)
        _ = p.startFinished(success: true, now: t + 0.2)
        _ = p.deadlineReached(now: t + 0.7)
        // Second attempt succeeds with no new event: back to running.
        XCTAssertEqual(p.startFinished(success: true, now: t + 1), .none)
        XCTAssertEqual(p.state, .running)
    }

    /// Missing seam: the first buffer arriving before `startFinished` (buffer callback racing the
    /// `startCapture` completion) is not an event of the policy; it is the caller's job to translate it into
    /// `startFinished(success: true)`. Not testable purely here.

    // MARK: Adversarial

    func testNonFiniteAndNegativeTimesDoNotCrash() {
        var p = P()
        _ = p.streamStopped(code: Int.min, now: .nan)
        _ = p.deadlineReached(now: .infinity)
        _ = p.startFinished(success: false, now: -5)
        _ = p.sourceStale(now: .nan)
        _ = p.stop()
        XCTAssertFalse(p.isRecovering)
    }
}
