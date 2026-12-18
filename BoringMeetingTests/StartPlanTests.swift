import XCTest
@testable import BoringMeeting

// Unit tests for start-without-microphone: StartPlan, StopTrackPlan, error mapping, system-only source health and folder policy.

// MARK: - StartPlan (S1)

final class StartPlanTests: XCTestCase {
    func testTruthTable() {
        XCTAssertEqual(StartPlan.decide(micAbsent: false, systemStarted: true), .proceed)
        XCTAssertEqual(StartPlan.decide(micAbsent: false, systemStarted: false), .proceed)   // mic only, system failure swallowed
        XCTAssertEqual(StartPlan.decide(micAbsent: true, systemStarted: true), .proceed)     // system only
        XCTAssertEqual(StartPlan.decide(micAbsent: true, systemStarted: false), .failNoSources)
    }

    func testOnlyOneCombinationFails() {
        var failing: [(Bool, Bool)] = []
        for mic in [false, true] {
            for sys in [false, true] where StartPlan.decide(micAbsent: mic, systemStarted: sys) == .failNoSources {
                failing.append((mic, sys))
            }
        }
        XCTAssertEqual(failing.count, 1)
    }

    func testRepeatedCallsAreIdentical() {
        for _ in 0..<3 {
            XCTAssertEqual(StartPlan.decide(micAbsent: true, systemStarted: false), .failNoSources)
            XCTAssertEqual(StartPlan.decide(micAbsent: true, systemStarted: true), .proceed)
        }
    }
}

// MARK: - StopTrackPlan (S2)

final class StopTrackPlanTests: XCTestCase {
    func testTruthTable() {
        XCTAssertEqual(StopTrackPlan.decide(micFileExists: true, systemFileExists: true), .mix)
        XCTAssertEqual(StopTrackPlan.decide(micFileExists: true, systemFileExists: false), .micOnly)
        XCTAssertEqual(StopTrackPlan.decide(micFileExists: false, systemFileExists: true), .systemOnly)
        XCTAssertEqual(StopTrackPlan.decide(micFileExists: false, systemFileExists: false), .none)
    }

    func testRepeatedCallsAreIdentical() {
        for _ in 0..<3 {
            XCTAssertEqual(StopTrackPlan.decide(micFileExists: false, systemFileExists: true), .systemOnly)
        }
    }
}

// MARK: - Error mapping (S3)
// Q1 decision: "neither source" uses a NEW error/alert (spec section 4 alternative): AudioCaptureError.noAudioSources,
// title "No audio to record". Names follow spec section 4.

final class NoAudioSourcesFailureTests: XCTestCase {
    func testNoMicrophoneStillMapsToNoMicrophone() {
        let f = RecordingStartFailure.make(error: AudioCaptureError.noMicrophoneFound, mic: .granted)
        XCTAssertEqual(f, .noMicrophone)
        XCTAssertEqual(f?.title, "No microphone found")
    }

    func testDeniedMicStillWins() {
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.noMicrophoneFound, mic: .denied), .micDenied)
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .denied), .micDenied)
    }

    func testNoAudioSourcesAlert() {
        let f = RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .granted)
        XCTAssertEqual(f, .noAudioSources)
        XCTAssertEqual(f?.title, "No audio to record")
        XCTAssertEqual(f?.message, "No microphone was found and system audio could not be captured. Connect a microphone or choose an input device in System Settings > Sound, then try again.")
        XCTAssertNil(f?.pane)
        XCTAssertNotEqual(f, .noMicrophone)
    }

    func testNoAudioSourcesIsRepeatable() {
        let a = RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .granted)
        let b = RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .granted)
        XCTAssertEqual(a, b)
    }

    func testNotRetried() {
        XCTAssertFalse(StartRetryPolicy.shouldRetry(error: AudioCaptureError.noMicrophoneFound, attempt: 1))
        XCTAssertFalse(StartRetryPolicy.shouldRetry(error: AudioCaptureError.noAudioSources, attempt: 1))
        XCTAssertFalse(StartRetryPolicy.shouldRetry(error: AudioCaptureError.noAudioSources, attempt: 2))
    }
}

// MARK: - Source health for a system-only recording (S4)

final class SystemOnlySourceHealthTests: XCTestCase {
    private let sys: Set<CaptureSource> = [.systemAudio]
    private let now = Date(timeIntervalSince1970: 1_000)

    private func stale(lastSystem: TimeInterval?, monitorSystem: Bool = true) -> Set<CaptureSource> {
        SourceLossPolicy.staleSources(now: now, lastMic: nil, lastSystem: lastSystem.map { Date(timeIntervalSince1970: $0) },
                                      monitorSystem: monitorSystem, micRecovering: false, systemRecovering: false, timeout: 4)
    }

    func testNilMicClockNeverStale() {
        XCTAssertEqual(stale(lastSystem: 990), [.systemAudio])
        XCTAssertEqual(stale(lastSystem: 999), [])
    }

    func testNothingMonitoredNothingStale() {
        XCTAssertEqual(stale(lastSystem: nil), [])
        XCTAssertEqual(stale(lastSystem: 990, monitorSystem: false), [])
    }

    func testMicLossIgnoredWhenOnlySystemCaptured() {
        let l = SourceLoss(sources: [.microphone], atElapsed: 10)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(l), phase: .recording, captured: sys), .ignore)
    }

    func testSystemLossStopsWhenOnlySystemCaptured() {
        let l = SourceLoss(sources: [.systemAudio], atElapsed: 10)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(l), phase: .recording, captured: sys), .stop(.sourcesLost(l)))
    }

    func testBothLostRestrictedToSystem() {
        let l = SourceLoss(sources: [.microphone, .systemAudio], atElapsed: 5)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(l), phase: .recording, captured: sys),
                       .stop(.sourcesLost(SourceLoss(sources: sys, atElapsed: 5))))
    }

    func testWriteErrorAndSleepStopSystemOnly() {
        XCTAssertEqual(SourceLossPolicy.decide(issue: .writeError("x"), phase: .recording, captured: sys), .stop(.writeError))
        XCTAssertEqual(SourceLossPolicy.decide(issue: .willSleep(atElapsed: 3), phase: .recording, captured: sys),
                       .stop(.systemSleep(atElapsed: 3)))
    }

    func testNotRecordingPhaseIgnores() {
        let l = SourceLoss(sources: [.systemAudio], atElapsed: 1)
        for phase in [RecordingPhase.idle, .starting, .stopping] {
            XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(l), phase: phase, captured: sys), .ignore)
        }
    }
}

// MARK: - Folder policy with only system.caf (S5)

final class SystemOnlyFolderPolicyTests: XCTestCase {
    private typealias Entry = (name: String, bytes: Int64)
    private let limit = RecordingFolderPolicy.headerOnlyBytes

    func testSystemOnlyAtOrAboveLimitNotDiscardable() {
        XCTAssertFalse(RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: [("system.caf", limit)] as [Entry]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: [("system.caf", 5_000_000)] as [Entry]))
    }

    func testSystemOnlyHeaderSizedDiscardable() {
        XCTAssertTrue(RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: [("system.caf", 4_096)] as [Entry]))
        XCTAssertTrue(RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: [("system.caf", limit - 1)] as [Entry]))
        XCTAssertTrue(RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: [("system.caf", 0)] as [Entry]))
    }

    func testRepeatedCallsAreIdentical() {
        let e: [Entry] = [("system.caf", limit)]
        XCTAssertEqual(RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: e),
                       RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: e))
    }
}
