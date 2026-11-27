import XCTest
@testable import BoringMeeting

/// S2 of device-change-resilience: MicRestartCoalescer state machine (U5-U10) and ReconnectHint (U30).
/// Pure and deterministic: time is passed in as plain TimeInterval values, no sleeps.
final class MicRestartCoalescerTests: XCTestCase {

    private typealias C = MicRestartCoalescer

    /// Drives a fresh coalescer to `restarting(pending: false, attempt: 0)` with the first event at `t`.
    private func restartingAt(_ t: TimeInterval) -> (C, TimeInterval) {
        var c = C()
        _ = c.configChanged(now: t)
        let fire = t + C.settle
        _ = c.deadlineReached(now: fire)
        return (c, fire)
    }

    // MARK: constants

    func testConstants() {
        XCTAssertEqual(C.settle, 0.5)
        XCTAssertEqual(C.backoff, [0.5, 1.0, 2.0])
    }

    // MARK: U5 happy path

    func testInitialStateIsIdleAndNotRecovering() {
        let c = C()
        XCTAssertEqual(c.state, .idle)
        XCTAssertFalse(c.isRecovering)
    }

    func testConfigChangedSchedulesAfterSettle() {
        var c = C()
        XCTAssertEqual(c.configChanged(now: 10), .schedule(at: 10.5))
        XCTAssertEqual(c.state, .waiting(until: 10.5, attempt: 0))
        XCTAssertTrue(c.isRecovering)
    }

    func testDeadlineStartsRestart() {
        var c = C()
        _ = c.configChanged(now: 10)
        XCTAssertEqual(c.deadlineReached(now: 10.5), .restartNow)
        XCTAssertEqual(c.state, .restarting(pending: false, attempt: 0))
        XCTAssertTrue(c.isRecovering)
    }

    func testVerifiedSuccessReturnsToIdle() {
        var (c, t) = restartingAt(10)
        XCTAssertEqual(c.restartFinished(success: true, now: t + 0.3), .none)
        XCTAssertEqual(c.state, .idle)
        XCTAssertFalse(c.isRecovering)
    }

    func testNewEventAfterRecoveryStartsFreshCycle() {
        var (c, t) = restartingAt(10)
        _ = c.restartFinished(success: true, now: t + 0.3)
        XCTAssertEqual(c.configChanged(now: 100), .schedule(at: 100.5))
        XCTAssertEqual(c.state, .waiting(until: 100.5, attempt: 0))
    }

    func testDeadlineExactlyAtDeadlineFires() {
        var c = C()
        _ = c.configChanged(now: 0)
        XCTAssertEqual(c.deadlineReached(now: 0.5), .restartNow)
    }

    // MARK: U6 burst / debounce

    func testBurstMovesDeadlineAndNeverDropsEvent() {
        var c = C()
        XCTAssertEqual(c.configChanged(now: 0), .schedule(at: 0.5))
        XCTAssertEqual(c.configChanged(now: 0.1), .schedule(at: 0.6))
        XCTAssertEqual(c.configChanged(now: 0.2), .schedule(at: 0.7))
        XCTAssertEqual(c.state, .waiting(until: 0.7, attempt: 0))
    }

    func testBurstStaleTimersDoNothingAndOnlyLastFires() {
        var c = C()
        _ = c.configChanged(now: 0)
        _ = c.configChanged(now: 0.1)
        _ = c.configChanged(now: 0.2)
        XCTAssertEqual(c.deadlineReached(now: 0.5), .none)
        XCTAssertEqual(c.state, .waiting(until: 0.7, attempt: 0))
        XCTAssertEqual(c.deadlineReached(now: 0.6), .none)
        XCTAssertEqual(c.state, .waiting(until: 0.7, attempt: 0))
        XCTAssertEqual(c.deadlineReached(now: 0.7), .restartNow)
        XCTAssertEqual(c.state, .restarting(pending: false, attempt: 0))
    }

    func testBurstKeepsAttemptNumber() {
        var (c, t) = restartingAt(0)
        _ = c.restartFinished(success: false, now: t + 0.1)   // waiting attempt 1
        guard case .waiting(_, let attempt) = c.state else {
            return XCTFail("expected waiting, got \(c.state)")
        }
        XCTAssertEqual(attempt, 1)
        _ = c.configChanged(now: t + 0.2)
        guard case .waiting(let until, let attempt2) = c.state else {
            return XCTFail("expected waiting, got \(c.state)")
        }
        XCTAssertEqual(attempt2, 1)
        XCTAssertEqual(until, t + 0.2 + C.settle, accuracy: 1e-9)
    }

    func testDeadlineWhileRestartingDoesNotStartSecondRestart() {
        var (c, t) = restartingAt(0)
        XCTAssertEqual(c.deadlineReached(now: t + 5), .none)
        XCTAssertEqual(c.state, .restarting(pending: false, attempt: 0))
    }

    func testIdleIgnoresLateDeadlineAndFinish() {
        var c = C()
        XCTAssertEqual(c.deadlineReached(now: 5), .none)
        XCTAssertEqual(c.restartFinished(success: true, now: 5), .none)
        XCTAssertEqual(c.restartFinished(success: false, now: 5), .none)
        XCTAssertEqual(c.state, .idle)
    }

    // MARK: U7 backoff and give-up

    func testFailuresFollowBackoffThenGiveUp() {
        var (c, t) = restartingAt(0)          // fires at 0.5, attempt 0
        var now = t

        for (i, delay) in C.backoff.enumerated() {
            now += 1.0                         // verify timeout elapsed
            XCTAssertEqual(c.restartFinished(success: false, now: now), .schedule(at: now + delay),
                           "failure #\(i + 1)")
            XCTAssertEqual(c.state, .waiting(until: now + delay, attempt: i + 1))
            now += delay
            XCTAssertEqual(c.deadlineReached(now: now), .restartNow)
            XCTAssertEqual(c.state, .restarting(pending: false, attempt: i + 1))
        }

        now += 1.0
        XCTAssertEqual(c.restartFinished(success: false, now: now), .giveUp)
        XCTAssertFalse(c.isRecovering)
        XCTAssertEqual(c.state, .idle)
    }

    func testGiveUpWhenMaxWindowExceededEvenWithAttemptsLeft() {
        var (c, t) = restartingAt(0)
        XCTAssertEqual(c.restartFinished(success: false, now: t + 10.5), .giveUp)   // 11.0 > 10 s
        XCTAssertFalse(c.isRecovering)
    }

    func testNoGiveUpInsideMaxWindow() {
        var (c, _) = restartingAt(0)
        XCTAssertEqual(c.restartFinished(success: false, now: 9.0), .schedule(at: 9.5))
    }

    func testMaxWindowIsMeasuredFromFirstEvent() {
        var (c, t) = restartingAt(100)
        // 9 s after the first event: still inside the window.
        XCTAssertEqual(c.restartFinished(success: false, now: 109.0), .schedule(at: 109.5))
        _ = c.deadlineReached(now: 109.5)
        XCTAssertEqual(c.restartFinished(success: false, now: 110.5), .giveUp)
        _ = t
    }

    func testSuccessAfterFailureReturnsToIdle() {
        var (c, t) = restartingAt(0)
        _ = c.restartFinished(success: false, now: t + 1)
        _ = c.deadlineReached(now: t + 1.5)
        XCTAssertEqual(c.restartFinished(success: true, now: t + 1.7), .none)
        XCTAssertEqual(c.state, .idle)
    }

    func testAfterGiveUpNewEventStartsFreshCycleWithAttemptZero() {
        var (c, _) = restartingAt(0)
        XCTAssertEqual(c.restartFinished(success: false, now: 11), .giveUp)
        XCTAssertEqual(c.configChanged(now: 50), .schedule(at: 50.5))
        XCTAssertEqual(c.state, .waiting(until: 50.5, attempt: 0))
    }

    // MARK: U8 event during restarting

    func testEventDuringRestartingMarksPendingWithoutAction() {
        var (c, t) = restartingAt(0)
        XCTAssertEqual(c.configChanged(now: t + 0.2), .none)
        XCTAssertEqual(c.state, .restarting(pending: true, attempt: 0))
        XCTAssertTrue(c.isRecovering)
    }

    func testManyEventsDuringRestartingStayOnePending() {
        var (c, t) = restartingAt(0)
        for i in 1...5 { XCTAssertEqual(c.configChanged(now: t + Double(i) * 0.01), .none) }
        XCTAssertEqual(c.state, .restarting(pending: true, attempt: 0))
    }

    func testPendingEventReschedulesAfterSuccess() {
        var (c, t) = restartingAt(0)
        _ = c.configChanged(now: t + 0.2)
        let done = t + 0.4
        XCTAssertEqual(c.restartFinished(success: true, now: done), .schedule(at: done + C.settle))
        XCTAssertEqual(c.state, .waiting(until: done + C.settle, attempt: 0))
        XCTAssertEqual(c.deadlineReached(now: done + C.settle), .restartNow)
    }

    func testPendingEventStillFollowsBackoffAfterFailure() {
        var (c, t) = restartingAt(0)
        _ = c.configChanged(now: t + 0.2)
        let done = t + 1.0
        XCTAssertEqual(c.restartFinished(success: false, now: done), .schedule(at: done + C.backoff[0]))
        XCTAssertEqual(c.state, .waiting(until: done + C.backoff[0], attempt: 1))
    }

    // MARK: U9 stop

    func testStopFromIdle() {
        var c = C()
        c.stop()
        assertTerminal(&c)
    }

    func testStopFromWaiting() {
        var c = C()
        _ = c.configChanged(now: 0)
        c.stop()
        assertTerminal(&c)
    }

    func testStopFromRestarting() {
        var (c, _) = restartingAt(0)
        c.stop()
        assertTerminal(&c)
    }

    func testStopFromRestartingWithPending() {
        var (c, t) = restartingAt(0)
        _ = c.configChanged(now: t + 0.1)
        c.stop()
        assertTerminal(&c)
    }

    func testStopFromBackoffWaiting() {
        var (c, t) = restartingAt(0)
        _ = c.restartFinished(success: false, now: t + 1)
        c.stop()
        assertTerminal(&c)
    }

    func testStopIsIdempotent() {
        var c = C()
        c.stop()
        c.stop()
        assertTerminal(&c)
    }

    private func assertTerminal(_ c: inout C, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(c.state, .stopped, file: file, line: line)
        XCTAssertFalse(c.isRecovering, file: file, line: line)
        XCTAssertEqual(c.configChanged(now: 100), .none, file: file, line: line)
        XCTAssertEqual(c.sourceStale(now: 100), .none, file: file, line: line)
        XCTAssertEqual(c.deadlineReached(now: 1000), .none, file: file, line: line)
        XCTAssertEqual(c.restartFinished(success: true, now: 1000), .none, file: file, line: line)
        XCTAssertEqual(c.restartFinished(success: false, now: 1000), .none, file: file, line: line)
        XCTAssertEqual(c.state, .stopped, file: file, line: line)
        XCTAssertFalse(c.isRecovering, file: file, line: line)
    }

    // MARK: U10 stale trigger

    func testSourceStaleWhenIdleStartsRebuild() {
        var c = C()
        XCTAssertEqual(c.sourceStale(now: 20), .schedule(at: 20.5))
        XCTAssertEqual(c.state, .waiting(until: 20.5, attempt: 0))
        XCTAssertEqual(c.deadlineReached(now: 20.5), .restartNow)
    }

    func testSourceStaleWhileWaitingIsIgnored() {
        var c = C()
        _ = c.configChanged(now: 0)
        XCTAssertEqual(c.sourceStale(now: 0.2), .none)
        XCTAssertEqual(c.state, .waiting(until: 0.5, attempt: 0))
    }

    func testSourceStaleWhileRestartingIsIgnored() {
        var (c, t) = restartingAt(0)
        XCTAssertEqual(c.sourceStale(now: t + 1), .none)
        XCTAssertEqual(c.state, .restarting(pending: false, attempt: 0))
    }

    func testStaleRebuildWithNoBufferCountsAsFailureAndBacksOff() {
        var c = C()
        _ = c.sourceStale(now: 0)
        _ = c.deadlineReached(now: 0.5)
        // verify timeout (1.5 s) expires without a first buffer -> caller reports failure.
        XCTAssertEqual(c.restartFinished(success: false, now: 2.0), .schedule(at: 2.5))
        XCTAssertTrue(c.isRecovering)
    }

    // MARK: re-arm contract and max window under event streams

    func testEarlyDeadlineKeepsWaitingThenLaterDeadlineRestarts() {
        var c = C()
        _ = c.configChanged(now: 0)
        XCTAssertEqual(c.deadlineReached(now: 0.3), .none)
        XCTAssertEqual(c.state, .waiting(until: 0.5, attempt: 0))
        XCTAssertEqual(c.deadlineReached(now: 0.6), .restartNow)
        XCTAssertEqual(c.state, .restarting(pending: false, attempt: 0))
    }

    func testEventStreamAtAttemptZeroNeverGivesUp() {
        var c = C()
        var now: TimeInterval = 0
        for _ in 0..<200 {
            XCTAssertEqual(c.configChanged(now: now), .schedule(at: now + C.settle))
            now += 0.2
        }
        XCTAssertTrue(c.isRecovering)
    }

    func testEventStreamWhileBackoffWaitingGivesUpAfterMaxWindow() {
        var (c, t) = restartingAt(0)
        _ = c.restartFinished(success: false, now: t + 0.5)   // waiting, attempt 1
        XCTAssertEqual(c.configChanged(now: 5), .schedule(at: 5.5))
        XCTAssertEqual(c.configChanged(now: 10.0), .schedule(at: 10.5))   // exactly 10 s: not over
        XCTAssertEqual(c.configChanged(now: 10.5), .giveUp)
        XCTAssertFalse(c.isRecovering)
    }

    // MARK: U11 staleSources

    private func stale(lastMic: TimeInterval?, lastSystem: TimeInterval?, monitorSystem: Bool = true,
                       micRecovering: Bool = false, systemRecovering: Bool = false) -> Set<CaptureSource> {
        let now = Date(timeIntervalSince1970: 1_000)
        return SourceLossPolicy.staleSources(
            now: now,
            lastMic: lastMic.map { Date(timeIntervalSince1970: $0) },
            lastSystem: lastSystem.map { Date(timeIntervalSince1970: $0) },
            monitorSystem: monitorSystem, micRecovering: micRecovering,
            systemRecovering: systemRecovering, timeout: 4)
    }

    func testStaleSourcesNothingStale() {
        XCTAssertEqual(stale(lastMic: 999, lastSystem: 999), [])
    }

    func testStaleSourcesBothStale() {
        XCTAssertEqual(stale(lastMic: 990, lastSystem: 990), [.microphone, .systemAudio])
    }

    func testStaleSourcesExactlyAtTimeoutIsNotStale() {
        XCTAssertEqual(stale(lastMic: 996, lastSystem: 996), [])
        XCTAssertEqual(stale(lastMic: 995.9, lastSystem: 996), [.microphone])
    }

    func testStaleSourcesSystemNotMonitored() {
        XCTAssertEqual(stale(lastMic: 990, lastSystem: 990, monitorSystem: false), [.microphone])
    }

    func testStaleSourcesRecoveringExcluded() {
        XCTAssertEqual(stale(lastMic: 990, lastSystem: 990, micRecovering: true), [.systemAudio])
        XCTAssertEqual(stale(lastMic: 990, lastSystem: 990, systemRecovering: true), [.microphone])
        XCTAssertEqual(stale(lastMic: 990, lastSystem: 990, micRecovering: true, systemRecovering: true), [])
    }

    // MARK: random sequences (R1: at most one restart in flight; stop is terminal)

    func testRandomSequencesNeverOverlapRestartsAndStopIsTerminal() {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 33
        }
        for _ in 0..<200 {
            var c = C()
            var now: TimeInterval = 0
            var inFlight = false
            var stopped = false
            for _ in 0..<60 {
                now += Double(next() % 800) / 1000.0
                let action: C.Action
                switch next() % 6 {
                case 0: action = c.configChanged(now: now)
                case 1: action = c.deadlineReached(now: now)
                case 2:
                    action = c.restartFinished(success: true, now: now)
                    inFlight = false
                case 3:
                    action = c.restartFinished(success: false, now: now)
                    inFlight = false
                case 4: action = c.sourceStale(now: now)
                default:
                    if next() % 10 == 0 { c.stop(); stopped = true }
                    action = .none
                }
                // restartFinished while not restarting must not clear a flight in progress incorrectly:
                // recompute from state to stay model-free.
                if case .restarting = c.state { /* in flight */ } else { inFlight = false }
                if action == .restartNow {
                    XCTAssertFalse(inFlight, "second restartNow without restartFinished")
                    inFlight = true
                }
                if stopped {
                    XCTAssertEqual(c.state, .stopped)
                    XCTAssertTrue(action == .none)
                }
            }
        }
    }

    // MARK: U30 ReconnectHint

    func testHintNilSinceIsFalse() {
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: nil, now: 100))
    }

    func testHintHiddenBeforeOneSecond() {
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 10, now: 10))
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 10, now: 10.9))
    }

    func testHintExactlyOneSecondIsHidden() {
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 10, now: 11.0))
    }

    func testHintShownAfterOneSecond() {
        XCTAssertTrue(ReconnectHint.shouldShow(recoveringSince: 10, now: 11.1))
        XCTAssertTrue(ReconnectHint.shouldShow(recoveringSince: 10, now: 20))
    }

    func testHintCustomDelay() {
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 0, now: 2.0, delay: 2.0))
        XCTAssertTrue(ReconnectHint.shouldShow(recoveringSince: 0, now: 2.1, delay: 2.0))
    }

    func testHintClockGoingBackwardsOrNonFiniteIsHidden() {
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 10, now: 5))
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 10, now: .nan))
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: .nan, now: 20))
    }

    func testHintClearsWhenRecoveryEnds() {
        // The caller passes nil once recovery ended (success, give-up or stop).
        XCTAssertTrue(ReconnectHint.shouldShow(recoveringSince: 0, now: 5))
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: nil, now: 5))
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: nil, now: 500))
    }

    func testHintFollowsCoalescerLifecycle() {
        // Fast recovery (< 1 s): no flash. Slow recovery: shown, then cleared on success.
        var c = C()
        var since: TimeInterval?
        _ = c.configChanged(now: 0); since = c.isRecovering ? 0 : nil
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: since, now: 0.6))
        _ = c.deadlineReached(now: 0.5)
        _ = c.restartFinished(success: false, now: 2.0)
        XCTAssertTrue(c.isRecovering)
        XCTAssertTrue(ReconnectHint.shouldShow(recoveringSince: since, now: 2.0))
        _ = c.deadlineReached(now: 2.5)
        _ = c.restartFinished(success: true, now: 2.7)
        since = c.isRecovering ? since : nil
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: since, now: 2.8))
    }

    // MARK: U31 isVisible

    func testIsVisibleNotRecordingIsFalse() {
        XCTAssertFalse(ReconnectHint.isVisible(recovering: true, since: 0, now: 5, phaseIsRecording: false))
    }

    func testIsVisibleNilSinceIsFalse() {
        XCTAssertFalse(ReconnectHint.isVisible(recovering: true, since: nil, now: 5, phaseIsRecording: true))
    }

    func testIsVisibleNotRecoveringIsFalse() {
        XCTAssertFalse(ReconnectHint.isVisible(recovering: false, since: 0, now: 5, phaseIsRecording: true))
    }

    func testIsVisibleDelayBoundary() {
        XCTAssertFalse(ReconnectHint.isVisible(recovering: true, since: 0, now: 0.9, phaseIsRecording: true))
        XCTAssertFalse(ReconnectHint.isVisible(recovering: true, since: 0, now: 1.0, phaseIsRecording: true))
        XCTAssertTrue(ReconnectHint.isVisible(recovering: true, since: 0, now: 1.1, phaseIsRecording: true))
    }

    func testIsVisibleClearsWhenRecoveryEndsOrPhaseLeavesRecording() {
        XCTAssertTrue(ReconnectHint.isVisible(recovering: true, since: 0, now: 5, phaseIsRecording: true))
        XCTAssertFalse(ReconnectHint.isVisible(recovering: false, since: nil, now: 5, phaseIsRecording: true))
        XCTAssertFalse(ReconnectHint.isVisible(recovering: true, since: 0, now: 5, phaseIsRecording: false))
    }

    func testCaptions() {
        XCTAssertEqual(ReconnectHint.caption(compact: false), "Reconnecting audio...")
        XCTAssertEqual(ReconnectHint.caption(compact: true), "Reconnecting...")
    }
}
