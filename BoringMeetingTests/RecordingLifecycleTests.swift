import XCTest
import AVFoundation
@testable import BoringMeeting

// Unit tests for the recording lifecycle helpers: phase, permissions, start failures, retries, preflight, stop fallback, termination, folder naming.

// MARK: - RecordingPhase

final class RecordingPhaseTests: XCTestCase {
    private typealias P = RecordingPhase
    private typealias E = RecordingEvent

    func testFullTruthTable() {
        let phases: [P] = [.idle, .starting, .recording, .stopping]
        let events: [E] = [.startRequested, .startSucceeded, .startFailed, .stopRequested, .stopFinished]
        let changes: [String: P] = [
            "idle/startRequested": .starting,
            "starting/startSucceeded": .recording,
            "starting/startFailed": .idle,
            "starting/stopRequested": .stopping,
            "recording/stopRequested": .stopping,
            "stopping/startSucceeded": .stopping,
            "stopping/startFailed": .idle,
            "stopping/stopFinished": .idle,
        ]
        for p in phases {
            for e in events {
                let expected = changes["\(p)/\(e)"] ?? p
                XCTAssertEqual(P.next(p, e), expected, "\(p) + \(e)")
            }
        }
    }

    func testInertPairs() {
        XCTAssertEqual(P.next(.idle, .stopFinished), .idle)
        XCTAssertEqual(P.next(.idle, .startSucceeded), .idle)
        XCTAssertEqual(P.next(.idle, .stopRequested), .idle)
        XCTAssertEqual(P.next(.stopping, .stopRequested), .stopping)
        XCTAssertEqual(P.next(.stopping, .startRequested), .stopping)
        XCTAssertEqual(P.next(.recording, .startRequested), .recording)
        XCTAssertEqual(P.next(.recording, .startSucceeded), .recording)
        XCTAssertEqual(P.next(.recording, .stopFinished), .recording)
    }

    func testDerivedFlags() {
        XCTAssertFalse(P.idle.isActive)
        XCTAssertTrue(P.starting.isActive)
        XCTAssertTrue(P.recording.isActive)
        XCTAssertTrue(P.stopping.isActive)

        XCTAssertFalse(P.idle.showsAsRecording)
        XCTAssertTrue(P.starting.showsAsRecording)
        XCTAssertTrue(P.recording.showsAsRecording)
        XCTAssertFalse(P.stopping.showsAsRecording)

        XCTAssertFalse(P.idle.isFinalizing)
        XCTAssertFalse(P.starting.isFinalizing)
        XCTAssertFalse(P.recording.isFinalizing)
        XCTAssertTrue(P.stopping.isFinalizing)
    }

    func testRepeatedEventsAreIdempotentAfterFirst() {
        var p = P.idle
        p = P.next(p, .startRequested)
        p = P.next(p, .startRequested)
        XCTAssertEqual(p, .starting)
        p = P.next(p, .stopRequested)
        p = P.next(p, .stopRequested)
        XCTAssertEqual(p, .stopping)
        p = P.next(p, .stopFinished)
        p = P.next(p, .stopFinished)
        XCTAssertEqual(p, .idle)
    }

    func testStopDuringStartingLateSuccessThenFinishReturnsToIdle() {
        var p = P.idle
        for e in [E.startRequested, .stopRequested, .startSucceeded, .stopFinished] { p = P.next(p, e) }
        XCTAssertEqual(p, .idle)
    }
}

// MARK: - PermissionGate

final class PermissionGateTests: XCTestCase {
    func testAVStatusMapping() {
        XCTAssertEqual(PermissionState(avStatus: .authorized), .granted)
        XCTAssertEqual(PermissionState(avStatus: .denied), .denied)
        XCTAssertEqual(PermissionState(avStatus: .restricted), .denied)
        XCTAssertEqual(PermissionState(avStatus: .notDetermined), .notDetermined)
    }

    func testScreenPreflightMapping() {
        XCTAssertEqual(PermissionState(screenPreflightGranted: true, requestedBefore: false), .granted)
        XCTAssertEqual(PermissionState(screenPreflightGranted: true, requestedBefore: true), .granted)
        XCTAssertEqual(PermissionState(screenPreflightGranted: false, requestedBefore: true), .denied)
        XCTAssertEqual(PermissionState(screenPreflightGranted: false, requestedBefore: false), .notDetermined)
    }

    func testEvaluateMatrix() {
        let all: [PermissionState] = [.granted, .denied, .notDetermined]
        for mic in all {
            for screen in all {
                let expected: PermissionGateOutcome
                if mic == .denied { expected = .blocked(.micDenied) }
                else if screen == .denied { expected = .blocked(.screenDenied) }
                else if mic == .notDetermined || screen == .notDetermined { expected = .waitForSystemPrompt }
                else { expected = .proceed }
                XCTAssertEqual(PermissionGate.evaluate(mic: mic, screen: screen), expected, "mic \(mic) screen \(screen)")
            }
        }
    }

    func testEvaluateIsRepeatable() {
        let a = PermissionGate.evaluate(mic: .granted, screen: .denied)
        let b = PermissionGate.evaluate(mic: .granted, screen: .denied)
        XCTAssertEqual(a, b)
    }
}

// MARK: - RecordingStartFailure

final class RecordingStartFailureTests: XCTestCase {
    private struct Plain: Error {}
    private struct Described: LocalizedError { var errorDescription: String? { "  first line  \nsecond line" } }

    func testNilForCancellationAndAlreadyRecording() {
        XCTAssertNil(RecordingStartFailure.make(error: CancellationError(), mic: .granted))
        XCTAssertNil(RecordingStartFailure.make(error: AudioCaptureError.alreadyRecording, mic: .granted))
        // first match wins, even when mic is denied
        XCTAssertNil(RecordingStartFailure.make(error: CancellationError(), mic: .denied))
        XCTAssertNil(RecordingStartFailure.make(error: AudioCaptureError.alreadyRecording, mic: .denied))
    }

    func testDeniedMicWithGenericEngineErrorGivesMicDenied() {
        let f = RecordingStartFailure.make(error: AudioCaptureError.audioEngineStartFailed("x"), mic: .denied)
        XCTAssertEqual(f, .micDenied)
        XCTAssertEqual(RecordingStartFailure.make(error: Plain(), mic: .denied), .micDenied)
        // mic denied wins over screen denied and noMicrophone
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.screenRecordingPermissionDenied, mic: .denied), .micDenied)
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.noMicrophoneFound, mic: .denied), .micDenied)
    }

    func testPermissionErrors() {
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.microphonePermissionDenied, mic: .granted), .micDenied)
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.screenRecordingPermissionDenied, mic: .granted), .screenDenied)
    }

    func testNoMicrophone() {
        for e in [AudioCaptureError.noMicrophoneFound, .microphoneDisconnected] {
            let f = RecordingStartFailure.make(error: e, mic: .granted)
            XCTAssertEqual(f?.title, "No microphone found")
            XCTAssertEqual(f?.message, "Connect a microphone or choose an input device in System Settings > Sound, then try again.")
            XCTAssertNil(f?.pane)
        }
    }

    func testNoAudioSources() {
        let f = RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .granted)
        XCTAssertEqual(f?.title, "No audio to record")
        XCTAssertEqual(f?.message, "No microphone was found and system audio could not be captured. Connect a microphone or choose an input device in System Settings > Sound, then try again.")
        XCTAssertNil(f?.pane)
        XCTAssertEqual(f, RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .granted))
    }

    func testNoAudioSourcesDoesNotLookLikeNoMicrophone() {
        let a = RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .granted)
        let b = RecordingStartFailure.make(error: AudioCaptureError.noMicrophoneFound, mic: .granted)
        XCTAssertNotEqual(a, b)
    }

    func testMicDeniedWinsOverNoAudioSources() {
        XCTAssertEqual(RecordingStartFailure.make(error: AudioCaptureError.noAudioSources, mic: .denied), .micDenied)
    }

    func testDiskFull() {
        let f = RecordingStartFailure.make(error: AudioCaptureError.diskFull, mic: .granted)
        XCTAssertEqual(f?.title, "Not enough disk space")
        XCTAssertEqual(f?.message, "There is not enough free space to start recording. Free up some space and try again.")
        XCTAssertNil(f?.pane)
    }

    func testFileCreationWithAndWithoutDetail() {
        let f = RecordingStartFailure.make(error: AudioCaptureError.fileCreationFailed("no permission"), mic: .granted)
        XCTAssertEqual(f?.title, "Could not create the recording file")
        XCTAssertEqual(f?.message, "Check that the disk has free space and try again.\n\nDetails: no permission")
        XCTAssertNil(f?.pane)

        let g = RecordingStartFailure.make(error: AudioCaptureError.fileCreationFailed(""), mic: .granted)
        XCTAssertEqual(g?.message, "Check that the disk has free space and try again.")
    }

    func testGenericCases() {
        let base = "The audio input could not be started. Check that your microphone works and is not in use by another app, then try again."
        let f = RecordingStartFailure.make(error: AudioCaptureError.audioEngineStartFailed("engine broke"), mic: .granted)
        XCTAssertEqual(f?.title, "Could not start recording")
        XCTAssertEqual(f?.message, base + "\n\nDetails: engine broke")
        XCTAssertNil(f?.pane)

        let empty = RecordingStartFailure.make(error: AudioCaptureError.audioEngineStartFailed(""), mic: .granted)
        XCTAssertEqual(empty?.message, base)

        let others: [Error] = [AudioCaptureError.invalidAudioFormat, AudioCaptureError.streamCreationFailed("s"),
                               AudioCaptureError.formatConversionFailed, Plain(), Described()]
        for e in others {
            let r = RecordingStartFailure.make(error: e, mic: .granted)
            XCTAssertEqual(r?.title, "Could not start recording", "\(e)")
            XCTAssertNil(r?.pane)
        }
    }

    func testMicDeniedStrings() {
        let f = RecordingStartFailure.micDenied
        XCTAssertEqual(f.title, "Microphone access is off")
        XCTAssertEqual(f.message, "BoringMeeting cannot record because microphone access is turned off. Open System Settings, allow BoringMeeting under Privacy & Security > Microphone, then try again.")
        XCTAssertEqual(f.pane, .microphone)
    }

    func testScreenDeniedStrings() {
        let f = RecordingStartFailure.screenDenied
        XCTAssertEqual(f.title, "Screen Recording access is off")
        XCTAssertEqual(f.message, "BoringMeeting needs Screen Recording permission to capture the audio of other participants. Open System Settings, allow BoringMeeting under Privacy & Security > Screen & System Audio Recording, then try again.")
        XCTAssertEqual(f.pane, .screenRecording)
    }

    func testPaneURLs() {
        XCTAssertEqual(RecordingStartFailure.SettingsPane.microphone.url.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        XCTAssertEqual(RecordingStartFailure.SettingsPane.screenRecording.url.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    func testDetailUsesAssociatedString() {
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed("boom")), "boom")
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.fileCreationFailed("nope")), "nope")
    }

    func testDetailFirstLineTrimmedAndFallsBackToLocalizedDescription() {
        XCTAssertEqual(RecordingStartFailure.detail(for: Described()), "first line")
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed("  a b  \nsecond")), "a b")
    }

    func testDetailCapsAt160() {
        let long = String(repeating: "x", count: 500)
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed(long)).count, 160)
        let exact = String(repeating: "y", count: 160)
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed(exact)), exact)
    }

    func testDetailEmpty() {
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed("")), "")
        XCTAssertEqual(RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed("   \t ")), "")
    }

    func testDetailAdversarial() {
        // multi-byte characters must not crash or split
        let emoji = String(repeating: "\u{1F600}", count: 300)
        let d = RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed(emoji))
        XCTAssertEqual(d.count, 160)
        let crlf = RecordingStartFailure.detail(for: AudioCaptureError.audioEngineStartFailed("one\r\ntwo"))
        XCTAssertEqual(crlf, "one")
    }

    func testMakeIsRepeatable() {
        let e = AudioCaptureError.diskFull
        XCTAssertEqual(RecordingStartFailure.make(error: e, mic: .granted), RecordingStartFailure.make(error: e, mic: .granted))
    }
}

// MARK: - StartRetryPolicy

final class StartRetryPolicyTests: XCTestCase {
    private struct Plain: Error {}

    func testDelay() {
        XCTAssertEqual(StartRetryPolicy.delay, 1.0)
    }

    func testRetriableOnFirstAttempt() {
        XCTAssertTrue(StartRetryPolicy.shouldRetry(error: AudioCaptureError.audioEngineStartFailed("x"), attempt: 1))
        XCTAssertTrue(StartRetryPolicy.shouldRetry(error: AudioCaptureError.invalidAudioFormat, attempt: 1))
        XCTAssertTrue(StartRetryPolicy.shouldRetry(error: Plain(), attempt: 1))
    }

    func testNeverRetriable() {
        let errors: [Error] = [
            CancellationError(),
            AudioCaptureError.microphonePermissionDenied, AudioCaptureError.screenRecordingPermissionDenied,
            AudioCaptureError.diskFull, AudioCaptureError.fileCreationFailed("x"),
            AudioCaptureError.noMicrophoneFound, AudioCaptureError.microphoneDisconnected,
            AudioCaptureError.alreadyRecording, AudioCaptureError.streamCreationFailed("x"),
            AudioCaptureError.noDisplayFound,
        ]
        for e in errors {
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: 1), "\(e)")
        }
    }

    func testNoAudioSourcesRetriedOnceOnAttemptOneOnly() {
        let e = AudioCaptureError.noAudioSources
        XCTAssertTrue(StartRetryPolicy.shouldRetry(error: e, attempt: 1))
        for attempt in [Int.min, -1, 0, 2, 3, Int.max] {
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: attempt), "attempt \(attempt)")
        }
        // repeated calls give the same answer
        XCTAssertTrue(StartRetryPolicy.shouldRetry(error: e, attempt: 1))
        XCTAssertFalse(StartRetryPolicy.shouldRetry(error: CancellationError(), attempt: 1))
    }

    func testOtherAttemptsNeverRetry() {
        let retriable: [Error] = [AudioCaptureError.audioEngineStartFailed("x"), AudioCaptureError.invalidAudioFormat, Plain()]
        for e in retriable {
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: 2), "\(e)")
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: 3), "\(e)")
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: 0), "\(e)")
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: -1), "\(e)")
            XCTAssertFalse(StartRetryPolicy.shouldRetry(error: e, attempt: Int.max), "\(e)")
        }
    }
}

// MARK: - DiskSpace / RecordingPreflight

final class RecordingPreflightTests: XCTestCase {
    func testThresholdConstant() {
        XCTAssertEqual(DiskSpace.warnThresholdBytes, 1_000_000_000)
    }

    func testLevel() {
        XCTAssertEqual(DiskSpace.level(freeBytes: nil), .unknown)
        XCTAssertEqual(DiskSpace.level(freeBytes: 0), .low)
        XCTAssertEqual(DiskSpace.level(freeBytes: 999_999_999), .low)
        XCTAssertEqual(DiskSpace.level(freeBytes: 1_000_000_000), .ok)
        XCTAssertEqual(DiskSpace.level(freeBytes: Int64.max), .ok)
    }

    func testLevelNegativeIsLow() {
        XCTAssertEqual(DiskSpace.level(freeBytes: -1), .low)
    }

    func testLevelCustomThreshold() {
        XCTAssertEqual(DiskSpace.level(freeBytes: 99, warnBelow: 100), .low)
        XCTAssertEqual(DiskSpace.level(freeBytes: 100, warnBelow: 100), .ok)
        XCTAssertEqual(DiskSpace.level(freeBytes: nil, warnBelow: 100), .unknown)
    }

    func testLowSpaceMessageContainsFormattedAmount() {
        for bytes: Int64 in [640_000_000, 0, 1, 999_999_999] {
            let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            let msg = DiskSpace.lowSpaceMessage(freeBytes: bytes)
            XCTAssertTrue(msg.contains(formatted), "\(bytes): \(msg)")
        }
    }

    func testLowSpaceMessageFullText() {
        let formatted = ByteCountFormatter.string(fromByteCount: 640_000_000, countStyle: .file)
        XCTAssertEqual(DiskSpace.lowSpaceMessage(freeBytes: 640_000_000),
                       "Only \(formatted) is free on the disk used for recordings. A long recording may stop when the disk is full. Free up some space, or record anyway.")
    }

    func testConfirmations() {
        func c(_ f: Int64?) -> [PreflightConfirmation] {
            RecordingPreflight.confirmations(freeBytes: f, transcriptionActive: false, warnEnabled: true)
        }
        XCTAssertEqual(c(500), [.lowDisk(freeBytes: 500)])
        XCTAssertEqual(c(0), [.lowDisk(freeBytes: 0)])
        XCTAssertEqual(c(999_999_999), [.lowDisk(freeBytes: 999_999_999)])
        XCTAssertEqual(c(1_000_000_000), [])
        XCTAssertEqual(c(nil), [])
    }

    // B6
    func testTranscriptionRunningWarnsFirst() {
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: nil, transcriptionActive: true, warnEnabled: true),
            [.transcriptionRunning])
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: 2_000_000_000, transcriptionActive: true, warnEnabled: true),
            [.transcriptionRunning])
    }

    func testTranscriptionActiveWarnOffGivesNone() {
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: nil, transcriptionActive: true, warnEnabled: false), [])
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: 2_000_000_000, transcriptionActive: true, warnEnabled: false), [])
    }

    func testWarnOffStillKeepsLowDisk() {
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: 10, transcriptionActive: true, warnEnabled: false),
            [.lowDisk(freeBytes: 10)])
    }

    func testBothConfirmationsInOrder() {
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: 10, transcriptionActive: true, warnEnabled: true),
            [.transcriptionRunning, .lowDisk(freeBytes: 10)])
    }

    func testInactiveTranscriptionNeverWarns() {
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: nil, transcriptionActive: false, warnEnabled: true), [])
        XCTAssertEqual(
            RecordingPreflight.confirmations(freeBytes: 10, transcriptionActive: false, warnEnabled: false),
            [.lowDisk(freeBytes: 10)])
    }

    func testConfirmationsRepeatedCallsAreStable() {
        let a = RecordingPreflight.confirmations(freeBytes: 10, transcriptionActive: true, warnEnabled: true)
        let b = RecordingPreflight.confirmations(freeBytes: 10, transcriptionActive: true, warnEnabled: true)
        XCTAssertEqual(a, b)
    }
}

// MARK: - StopFallback

final class StopFallbackTests: XCTestCase {
    func testThreshold() {
        XCTAssertEqual(StopFallback.minUsableBytes, 65_536)
        XCTAssertEqual(StopFallback.minUsableBytes, RecordingFolderPolicy.headerOnlyBytes)
    }

    func testFullMatrix() {
        let t = StopFallback.minUsableBytes
        let sizes: [Int64] = [0, t - 1, t, t + 1, 10_000_000]
        for mixOK in [false, true] {
            for bytes in sizes {
                let expected: StopFallbackDecision
                if mixOK { expected = .useNormalFile }
                else { expected = bytes >= t ? .useMicOnly : .fail }
                XCTAssertEqual(StopFallback.decide(mixSucceeded: mixOK, micBytes: bytes),
                               expected, "mix \(mixOK) bytes \(bytes)")
            }
        }
    }

    func testNegativeBytesTreatedAsUnusable() {
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: -1), .fail)
    }

    func testResultEquality() {
        let u = URL(fileURLWithPath: "/tmp/a.caf")
        XCTAssertEqual(RecordingStopResult.saved(u), .saved(u))
        XCTAssertNotEqual(RecordingStopResult.saved(u), .savedMicOnlyAfterMixFailure(u))
        XCTAssertNotEqual(RecordingStopResult.failed, .saved(u))
    }
}

// MARK: - TerminationPlan / OneShotFlag

final class TerminationPlanTests: XCTestCase {
    func testTimeout() {
        XCTAssertEqual(TerminationPlan.timeout, 30)
    }

    func testDecideMatrix() {
        XCTAssertEqual(TerminationPlan.decide(phase: .idle, isSystemQuit: false), .terminateNow)
        XCTAssertEqual(TerminationPlan.decide(phase: .idle, isSystemQuit: true), .terminateNow)
        XCTAssertEqual(TerminationPlan.decide(phase: .starting, isSystemQuit: false), .confirmThenFinalize)
        XCTAssertEqual(TerminationPlan.decide(phase: .recording, isSystemQuit: false), .confirmThenFinalize)
        XCTAssertEqual(TerminationPlan.decide(phase: .starting, isSystemQuit: true), .finalizeWithoutPrompt)
        XCTAssertEqual(TerminationPlan.decide(phase: .recording, isSystemQuit: true), .finalizeWithoutPrompt)
        XCTAssertEqual(TerminationPlan.decide(phase: .stopping, isSystemQuit: false), .waitForFinalize)
        XCTAssertEqual(TerminationPlan.decide(phase: .stopping, isSystemQuit: true), .waitForFinalize)
    }

    func testFourCC() {
        XCTAssertEqual(TerminationPlan.fourCC("quit"), 0x71756974)
        XCTAssertEqual(TerminationPlan.fourCC("shut"), 0x73687574)
        XCTAssertEqual(TerminationPlan.fourCC("why?"), 0x7768793F)
        XCTAssertEqual(TerminationPlan.fourCC("\0\0\0\u{1}"), 1)
    }

    func testIsSystemQuitReasons() {
        for s in ["shut", "rest", "rlgo", "logo"] {
            XCTAssertTrue(TerminationPlan.isSystemQuit(reasonCode: TerminationPlan.fourCC(s), powerOffNotified: false), s)
        }
        XCTAssertFalse(TerminationPlan.isSystemQuit(reasonCode: TerminationPlan.fourCC("quit"), powerOffNotified: false))
        XCTAssertFalse(TerminationPlan.isSystemQuit(reasonCode: nil, powerOffNotified: false))
        XCTAssertFalse(TerminationPlan.isSystemQuit(reasonCode: TerminationPlan.fourCC("zzzz"), powerOffNotified: false))
        XCTAssertFalse(TerminationPlan.isSystemQuit(reasonCode: 0, powerOffNotified: false))
        XCTAssertFalse(TerminationPlan.isSystemQuit(reasonCode: UInt32.max, powerOffNotified: false))
    }

    func testIsSystemQuitPowerOffNotified() {
        XCTAssertTrue(TerminationPlan.isSystemQuit(reasonCode: nil, powerOffNotified: true))
        XCTAssertTrue(TerminationPlan.isSystemQuit(reasonCode: TerminationPlan.fourCC("quit"), powerOffNotified: true))
        XCTAssertTrue(TerminationPlan.isSystemQuit(reasonCode: TerminationPlan.fourCC("shut"), powerOffNotified: true))
    }

    func testOneShotFlag() {
        var f = OneShotFlag()
        XCTAssertFalse(f.fired)
        XCTAssertTrue(f.fire())
        XCTAssertTrue(f.fired)
        XCTAssertFalse(f.fire())
        XCTAssertFalse(f.fire())
        XCTAssertTrue(f.fired)
    }

    func testOneShotFlagCopiesAreIndependent() {
        var a = OneShotFlag()
        var b = a
        XCTAssertTrue(a.fire())
        XCTAssertTrue(b.fire())
    }
}

// MARK: - RecordingFolderPolicy

final class RecordingFolderPolicyTests: XCTestCase {
    private let small: Int64 = 100

    func testConstant() {
        XCTAssertEqual(RecordingFolderPolicy.headerOnlyBytes, 65_536)
    }

    func testEmptyIsDiscardable() {
        XCTAssertTrue(RecordingFolderPolicy.isDiscardable(entries: []))
    }

    func testHeaderOnlyMicAndSystem() {
        XCTAssertTrue(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", small)]))
        XCTAssertTrue(RecordingFolderPolicy.isDiscardable(entries: [("system.caf", small)]))
        XCTAssertTrue(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", 0), ("system.caf", 65_535)]))
    }

    func testRealSizeNotDiscardable() {
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", 65_536)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", 5_000_000)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", small), ("system.caf", 65_536)]))
    }

    func testForeignNameNotDiscardable() {
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("notes.txt", 1)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", small), ("other.caf", small)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("MIC.CAF", small)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("sub/mic.caf", small)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("", 0)]))
    }

    func testMixedCafPresentNotDiscardable() {
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mixed.caf", small)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", small), ("mixed.caf", 0)]))
    }

    func testNegativeSizeIsBelowThresholdSoDiscardable() {
        // Spec rule: only mic.caf/system.caf, each smaller than headerOnlyBytes. -1 < 65_536.
        XCTAssertTrue(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", -1)]))
        XCTAssertFalse(RecordingFolderPolicy.isDiscardable(entries: [("mic.caf", -1), ("mixed.caf", -1)]))
    }
}
