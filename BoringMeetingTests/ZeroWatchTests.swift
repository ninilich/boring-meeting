import XCTest
@testable import BoringMeeting

/// S6 of device-change-resilience: ZeroWatch (D5) and DefaultInputChangeDecision.
/// Pure and deterministic: time and buffers are injected.
final class ZeroWatchTests: XCTestCase {

    private typealias W = ZeroWatch

    private func zeroAllZero(_ samples: [Float]) -> Bool {
        samples.withUnsafeBufferPointer { W.isAllZero($0) }
    }

    // MARK: ZeroWatch

    func testThresholdIs30() {
        XCTAssertEqual(W.threshold, 30)
    }

    func testFirstZeroBufferDoesNothing() {
        var w = W()
        XCTAssertEqual(w.ingest(allZero: true, at: 0), .none)
    }

    func testJustBeforeThresholdDoesNothing() {
        var w = W()
        _ = w.ingest(allZero: true, at: 10)
        XCTAssertEqual(w.ingest(allZero: true, at: 39.999), .none)
    }

    func testExactlyThresholdFires() {
        var w = W()
        _ = w.ingest(allZero: true, at: 10)
        XCTAssertEqual(w.ingest(allZero: true, at: 40), .requestReattach)
    }

    func testAfterThresholdFires() {
        var w = W()
        _ = w.ingest(allZero: true, at: 0)
        XCTAssertEqual(w.ingest(allZero: true, at: 45), .requestReattach)
    }

    func testOnlyOneRequestPerEpisode() {
        var w = W()
        var fired = 0
        var t: TimeInterval = 0
        while t <= 600 {
            if w.ingest(allZero: true, at: t) == .requestReattach { fired += 1 }
            t += 1
        }
        XCTAssertEqual(fired, 1)
    }

    func testNonZeroBufferResetsAndRearms() {
        var w = W()
        _ = w.ingest(allZero: true, at: 0)
        XCTAssertEqual(w.ingest(allZero: true, at: 30), .requestReattach)
        XCTAssertEqual(w.ingest(allZero: false, at: 31), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 32), .none)   // new episode start
        XCTAssertEqual(w.ingest(allZero: true, at: 61.9), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 62), .requestReattach)
    }

    func testNonZeroBeforeThresholdRestartsCount() {
        var w = W()
        _ = w.ingest(allZero: true, at: 0)
        _ = w.ingest(allZero: true, at: 29)
        XCTAssertEqual(w.ingest(allZero: false, at: 29.5), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 30), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 59.9), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 60), .requestReattach)
    }

    func testNormalSilenceNeverTriggers() {
        var w = W()
        for i in 0..<10_000 {
            XCTAssertEqual(w.ingest(allZero: false, at: TimeInterval(i)), .none)
        }
    }

    func testNonFiniteAndNegativeTimesIgnoredAndStateUnchanged() {
        var w = W()
        _ = w.ingest(allZero: true, at: 0)
        let before = w
        XCTAssertEqual(w.ingest(allZero: true, at: .nan), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: .infinity), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: -.infinity), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: -5), .none)
        XCTAssertEqual(w.ingest(allZero: false, at: .nan), .none)
        XCTAssertEqual(w.ingest(allZero: false, at: -1), .none)
        XCTAssertEqual(w, before)
        XCTAssertEqual(w.ingest(allZero: true, at: 30), .requestReattach)
    }

    func testInvalidTimeOnFreshWatchDoesNotStartEpisode() {
        var w = W()
        XCTAssertEqual(w.ingest(allZero: true, at: .nan), .none)
        XCTAssertEqual(w, W())
    }

    func testTimeGoingBackwardsDoesNotCrashOrFire() {
        var w = W()
        _ = w.ingest(allZero: true, at: 100)
        XCTAssertEqual(w.ingest(allZero: true, at: 50), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 129.9), .none)
    }

    func testResetClearsEpisodeAndRearms() {
        var w = W()
        _ = w.ingest(allZero: true, at: 0)
        XCTAssertEqual(w.ingest(allZero: true, at: 30), .requestReattach)
        w.reset()
        XCTAssertEqual(w, W())
        XCTAssertEqual(w.ingest(allZero: true, at: 31), .none)
        XCTAssertEqual(w.ingest(allZero: true, at: 61), .requestReattach)
    }

    func testIdenticalFeedsGiveIdenticalOutputs() {
        func run() -> [W.Action] {
            var w = W()
            return [0.0, 10, 30, 31, 40].map { w.ingest(allZero: true, at: $0) }
        }
        XCTAssertEqual(run(), run())
        XCTAssertEqual(run(), [.none, .none, .requestReattach, .none, .none])
    }

    // MARK: isAllZero

    func testIsAllZeroWithZeros() {
        XCTAssertTrue(zeroAllZero([0, 0, 0, 0]))
        XCTAssertTrue(zeroAllZero([0]))
    }

    func testIsAllZeroFalseForTinyNonZero() {
        XCTAssertFalse(zeroAllZero([0, 0, 1e-30, 0]))
        XCTAssertFalse(zeroAllZero([0, 0, 0, -1e-30]))
    }

    func testIsAllZeroTrueForNegativeZero() {
        XCTAssertTrue(zeroAllZero([-0.0, 0.0, -0.0]))
    }

    func testIsAllZeroFalseForNaNAndInfinity() {
        XCTAssertFalse(zeroAllZero([0, .nan]))
        XCTAssertFalse(zeroAllZero([.infinity, 0]))
    }

    func testIsAllZeroFalseForEmptyBuffer() {
        XCTAssertFalse(zeroAllZero([]))
        XCTAssertFalse(W.isAllZero(UnsafeBufferPointer<Float>(start: nil, count: 0)))
    }

    func testIsAllZeroNonZeroAtEitherEnd() {
        XCTAssertFalse(zeroAllZero([0.5, 0, 0]))
        XCTAssertFalse(zeroAllZero([0, 0, 0.5]))
    }

    // MARK: DefaultInputChangeDecision

    func testDecisionRequestsRestartOnlyWhileRecording() {
        XCTAssertEqual(DefaultInputChangeDecision.decide(phase: .recording), .requestRestart)
        XCTAssertEqual(DefaultInputChangeDecision.decide(phase: .idle), .ignore)
        XCTAssertEqual(DefaultInputChangeDecision.decide(phase: .starting), .ignore)
        XCTAssertEqual(DefaultInputChangeDecision.decide(phase: .stopping), .ignore)
    }

    func testDecisionIsRepeatable() {
        for _ in 0..<3 {
            XCTAssertEqual(DefaultInputChangeDecision.decide(phase: .recording), .requestRestart)
            XCTAssertEqual(DefaultInputChangeDecision.decide(phase: .stopping), .ignore)
        }
    }

    // MARK: coalescer integration

    func testListenerEventSchedulesThroughCoalescer() {
        var c = MicRestartCoalescer()
        XCTAssertEqual(c.configChanged(now: 100), .schedule(at: 100 + MicRestartCoalescer.settle))
    }

    func testZeroAttemptSchedulesThroughCoalescer() {
        var w = W()
        var c = MicRestartCoalescer()
        _ = w.ingest(allZero: true, at: 0)
        guard w.ingest(allZero: true, at: 30) == .requestReattach else {
            return XCTFail("expected re-attach")
        }
        XCTAssertEqual(c.configChanged(now: 30), .schedule(at: 30.5))
    }

    func testSimultaneousListenerAndZeroTriggersYieldOneRestart() {
        var c = MicRestartCoalescer()
        _ = c.configChanged(now: 30)                      // listener
        _ = c.configChanged(now: 30)                      // zero attempt
        XCTAssertEqual(c.state, .waiting(until: 30.5, attempt: 0))
        XCTAssertEqual(c.deadlineReached(now: 30.5), .restartNow)
        XCTAssertEqual(c.configChanged(now: 30.6), .none) // during restart: pending, no second start
        XCTAssertEqual(c.state, .restarting(pending: true, attempt: 0))
    }
}
