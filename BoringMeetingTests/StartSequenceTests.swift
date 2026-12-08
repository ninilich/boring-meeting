import XCTest
@testable import BoringMeeting

/// Pure helpers of the start sequence and loss bookkeeping (`StartSequence.swift`) plus `LateAttachPolicy.startedAbsent`.
final class StartSequenceTests: XCTestCase {
    private struct Other: Error {}

    // MARK: StartSequence.micResult

    func testMicResult_NoProbe_AbsentRegardlessOfError() {
        XCTAssertEqual(StartSequence.micResult(probe: false, startError: nil), .absent)
        XCTAssertEqual(StartSequence.micResult(probe: false, startError: Other()), .absent)
        XCTAssertEqual(StartSequence.micResult(probe: false, startError: AudioCaptureError.noMicrophoneFound), .absent)
    }

    func testMicResult_ProbeAndNoError_Started() {
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: nil), .started)
    }

    func testMicResult_NoMicrophoneFound_Absent() {
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: AudioCaptureError.noMicrophoneFound), .absent)
    }

    func testMicResult_OtherErrors_Failed() {
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: AudioCaptureError.audioEngineStartFailed("x")), .failed)
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: AudioCaptureError.invalidAudioFormat), .failed)
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: AudioCaptureError.noAudioSources), .failed)
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: Other()), .failed)
        XCTAssertEqual(StartSequence.micResult(probe: true, startError: CancellationError()), .failed)
    }

    // MARK: SystemStartGate.demote

    func testDemote_OnlyWhenMicAbsentSystemStartedNoFormat() {
        XCTAssertEqual(SystemStartGate.demote(mic: .absent, system: .started, hasFormat: false), .failed)
    }

    func testDemote_FormatPresentUnchanged() {
        XCTAssertEqual(SystemStartGate.demote(mic: .absent, system: .started, hasFormat: true), .started)
    }

    func testDemote_MicStartedUnchangedEvenWithoutFormat() {
        XCTAssertEqual(SystemStartGate.demote(mic: .started, system: .started, hasFormat: false), .started)
    }

    func testDemote_MicFailedUnchanged() {
        XCTAssertEqual(SystemStartGate.demote(mic: .failed, system: .started, hasFormat: false), .started)
    }

    func testDemote_NonStartedSystemUnchanged() {
        for system in [SourceStartResult.absent, .failed] {
            for mic in [SourceStartResult.started, .absent, .failed] {
                for format in [true, false] {
                    XCTAssertEqual(SystemStartGate.demote(mic: mic, system: system, hasFormat: format), system)
                }
            }
        }
    }

    // MARK: LossBookkeeping.policyTime

    func testPolicyTime_DeliveredUsesNow() {
        XCTAssertEqual(LossBookkeeping.policyTime(delivered: true, recordPolicyTime: 10, now: 50), 50)
        XCTAssertEqual(LossBookkeeping.policyTime(delivered: true, recordPolicyTime: nil, now: 50), 50)
    }

    func testPolicyTime_NoRecordUsesNowEvenIfNotDelivered() {
        XCTAssertEqual(LossBookkeeping.policyTime(delivered: false, recordPolicyTime: nil, now: 50), 50)
    }

    func testPolicyTime_NotDeliveredUsesAttachTime() {
        XCTAssertEqual(LossBookkeeping.policyTime(delivered: false, recordPolicyTime: 10, now: 50), 10)
        XCTAssertEqual(LossBookkeeping.policyTime(delivered: false, recordPolicyTime: 0, now: 50), 0)
    }

    // MARK: AllLostReport.make

    private func bothAbsent(micSince: TimeInterval, systemSince: TimeInterval) -> SourceAvailability {
        SourceAvailability(microphone: .absent(since: micSince, retry: true),
                           systemAudio: .absent(since: systemSince, retry: true))
    }

    func testAllLost_NilBeforeGrace() {
        let a = bothAbsent(micSince: 10, systemSince: 20)
        XCTAssertNil(AllLostReport.make(availability: a, everAttached: [.microphone], nowElapsed: 20))
        XCTAssertNil(AllLostReport.make(availability: a, everAttached: [.microphone], nowElapsed: 139.9))
    }

    func testAllLost_NilWhenOneAttached() {
        let a = SourceAvailability(microphone: .attached, systemAudio: .absent(since: 0, retry: true))
        XCTAssertNil(AllLostReport.make(availability: a, everAttached: [.microphone], nowElapsed: 10_000))
    }

    func testAllLost_AtGraceBoundaryUsesLastLossMoment() {
        let a = bothAbsent(micSince: 10, systemSince: 20)
        let report = AllLostReport.make(availability: a, everAttached: [.microphone, .systemAudio], nowElapsed: 140)
        XCTAssertEqual(report, SourceLoss(sources: [.microphone, .systemAudio], atElapsed: 20))
    }

    func testAllLost_SourcesAreEverAttached() {
        let a = bothAbsent(micSince: 0, systemSince: 30)
        let report = AllLostReport.make(availability: a, everAttached: [.systemAudio], nowElapsed: 200)
        XCTAssertEqual(report, SourceLoss(sources: [.systemAudio], atElapsed: 30))
    }

    func testAllLost_EmptyEverAttachedMeansBoth() {
        let a = bothAbsent(micSince: 0, systemSince: 0)
        let report = AllLostReport.make(availability: a, everAttached: [], nowElapsed: 500)
        XCTAssertEqual(report, SourceLoss(sources: [.microphone, .systemAudio], atElapsed: 0))
    }

    // MARK: DeviceEventThrottle.shouldTry

    func testThrottle_NoLastTryAlwaysTries() {
        XCTAssertTrue(DeviceEventThrottle.shouldTry(now: 0, lastTry: nil, minInterval: 3))
        XCTAssertTrue(DeviceEventThrottle.shouldTry(now: 100, lastTry: nil, minInterval: 3))
    }

    func testThrottle_BoundaryIsInclusive() {
        XCTAssertFalse(DeviceEventThrottle.shouldTry(now: 12.99, lastTry: 10, minInterval: 3))
        XCTAssertTrue(DeviceEventThrottle.shouldTry(now: 13, lastTry: 10, minInterval: 3))
        XCTAssertTrue(DeviceEventThrottle.shouldTry(now: 13.01, lastTry: 10, minInterval: 3))
    }

    func testThrottle_SameInstantBlockedUnlessZeroInterval() {
        XCTAssertFalse(DeviceEventThrottle.shouldTry(now: 10, lastTry: 10, minInterval: 3))
        XCTAssertTrue(DeviceEventThrottle.shouldTry(now: 10, lastTry: 10, minInterval: 0))
    }

    // MARK: SavedDuration.forStop

    func testSavedDuration_NonLostReasonsUseWallClock() {
        XCTAssertEqual(SavedDuration.forStop(reason: nil, wallClock: 100), 100)
        XCTAssertEqual(SavedDuration.forStop(reason: .writeError, wallClock: 100), 100)
        XCTAssertEqual(SavedDuration.forStop(reason: .systemSleep(atElapsed: 30), wallClock: 100), 100)
    }

    func testSavedDuration_SourcesLostUsesLossMoment() {
        let loss = SourceLoss(sources: [.microphone], atElapsed: 40)
        XCTAssertEqual(SavedDuration.forStop(reason: .sourcesLost(loss), wallClock: 160), 40)
    }

    func testSavedDuration_NegativeClampedToZero() {
        let loss = SourceLoss(sources: [.microphone], atElapsed: -5)
        XCTAssertEqual(SavedDuration.forStop(reason: .sourcesLost(loss), wallClock: 160), 0)
    }

    func testSavedDuration_LossAfterWallClockClampedToWallClock() {
        let loss = SourceLoss(sources: [.microphone], atElapsed: 500)
        XCTAssertEqual(SavedDuration.forStop(reason: .sourcesLost(loss), wallClock: 160), 160)
    }

    func testSavedDuration_LossEqualToWallClock() {
        let loss = SourceLoss(sources: [.systemAudio], atElapsed: 160)
        XCTAssertEqual(SavedDuration.forStop(reason: .sourcesLost(loss), wallClock: 160), 160)
    }

    // MARK: LateAttachPolicy.startedAbsent

    func testStartedAbsent_FirstRetryTwoSecondsAfterAttempt() {
        var p = LateAttachPolicy.startedAbsent(attemptedAt: 100)
        XCTAssertEqual(p.state, .waiting(until: 102, attempt: 1))
        XCTAssertEqual(p.deadlineReached(now: 101.9), .none)
        XCTAssertEqual(p.deadlineReached(now: 102), .tryNow)
    }

    func testStartedAbsent_EqualsOldPrimingSequence() {
        var old = LateAttachPolicy(startAbsent: true)
        _ = old.deadlineReached(now: 0.5)
        _ = old.tryFinished(success: false, now: 0.5)
        XCTAssertEqual(LateAttachPolicy.startedAbsent(attemptedAt: 0.5), old)
    }

    func testStartedAbsent_BackoffContinuesFiveTenFifteen() {
        var p = LateAttachPolicy.startedAbsent(attemptedAt: 0.5)
        var now = 2.5
        XCTAssertEqual(p.deadlineReached(now: now), .tryNow)
        XCTAssertEqual(p.tryFinished(success: false, now: now), .schedule(at: now + 5))
        now += 5
        XCTAssertEqual(p.deadlineReached(now: now), .tryNow)
        XCTAssertEqual(p.tryFinished(success: false, now: now), .schedule(at: now + 10))
        now += 10
        XCTAssertEqual(p.deadlineReached(now: now), .tryNow)
        XCTAssertEqual(p.tryFinished(success: false, now: now), .schedule(at: now + 15))
    }

    func testStartedAbsent_NonFiniteAttemptTimeDoesNotCrash() {
        var p = LateAttachPolicy.startedAbsent(attemptedAt: .nan)
        _ = p.deadlineReached(now: 10)
        XCTAssertFalse(p.isTrying && p.state == .stopped)
    }
}
