import XCTest
@testable import BoringMeeting

/// Pure source-loss policy tests.
final class SourceLossPolicyTests: XCTestCase {
    private let mic: Set<CaptureSource> = [.microphone]
    private let both: Set<CaptureSource> = [.microphone, .systemAudio]

    private func loss(_ s: Set<CaptureSource>, _ at: TimeInterval = 10) -> SourceLoss {
        SourceLoss(sources: s, atElapsed: at)
    }

    // MARK: decide

    func testNonRecordingPhasesIgnoreEverything() {
        let issues: [CaptureIssue] = [.sourcesLost(loss(mic)), .writeError("x"), .willSleep(atElapsed: 5)]
        for phase in [RecordingPhase.idle, .starting, .stopping] {
            for issue in issues {
                XCTAssertEqual(SourceLossPolicy.decide(issue: issue, phase: phase, captured: both), .ignore,
                               "\(phase) \(issue)")
            }
        }
    }

    func testWriteErrorStopsWhileRecording() {
        XCTAssertEqual(SourceLossPolicy.decide(issue: .writeError("disk"), phase: .recording, captured: both),
                       .stop(.writeError))
    }

    func testMicLostWithMicCapturedStops() {
        let l = loss(mic, 42)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(l), phase: .recording, captured: both),
                       .stop(.sourcesLost(l)))
    }

    func testSystemLostInMicOnlyRecordingIgnored() {
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(loss([.systemAudio])), phase: .recording, captured: mic),
                       .ignore)
    }

    func testBothLostIsOneStopNamingBoth() {
        let l = loss(both, 7)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(l), phase: .recording, captured: both),
                       .stop(.sourcesLost(l)))
    }

    func testLossRestrictedToCapturedSources() {
        let result = SourceLossPolicy.decide(issue: .sourcesLost(loss(both, 9)), phase: .recording, captured: mic)
        XCTAssertEqual(result, .stop(.sourcesLost(loss(mic, 9))))
    }

    func testEmptyLossAndEmptyCapturedIgnored() {
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(loss([])), phase: .recording, captured: both), .ignore)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .sourcesLost(loss(mic)), phase: .recording, captured: []), .ignore)
    }

    func testDecideIsIdempotent() {
        let issue = CaptureIssue.sourcesLost(loss(mic, 3))
        let a = SourceLossPolicy.decide(issue: issue, phase: .recording, captured: both)
        let b = SourceLossPolicy.decide(issue: issue, phase: .recording, captured: both)
        XCTAssertEqual(a, b)
    }

    // MARK: sleep

    func testWillSleepWhileRecordingStops() {
        XCTAssertEqual(SourceLossPolicy.decide(issue: .willSleep(atElapsed: 754), phase: .recording, captured: both),
                       .stop(.systemSleep(atElapsed: 754)))
        // Sleep stops even a mic-only recording.
        XCTAssertEqual(SourceLossPolicy.decide(issue: .willSleep(atElapsed: 1), phase: .recording, captured: mic),
                       .stop(.systemSleep(atElapsed: 1)))
    }

    func testWillSleepAfterStopAlreadyUnderwayIgnored() {
        // After a mic loss the phase is .stopping; the sleep issue must not produce a second stop.
        XCTAssertEqual(SourceLossPolicy.decide(issue: .willSleep(atElapsed: 20), phase: .stopping, captured: both), .ignore)
        XCTAssertEqual(SourceLossPolicy.decide(issue: .willSleep(atElapsed: 20), phase: .idle, captured: both), .ignore)
    }

    // MARK: messages

    func testStopMessageMic() {
        XCTAssertEqual(SourceLossPolicy.stopMessage(for: loss(mic, 754), saved: true),
                       "Recording stopped: the microphone was lost at 12:34. What was recorded is saved. Start a new recording to continue.")
    }

    func testStopMessageSystem() {
        XCTAssertEqual(SourceLossPolicy.stopMessage(for: loss([.systemAudio], 754), saved: true),
                       "Recording stopped: system audio was lost at 12:34. What was recorded is saved. Start a new recording to continue.")
    }

    func testStopMessageBoth() {
        XCTAssertEqual(SourceLossPolicy.stopMessage(for: loss(both, 754), saved: true),
                       "Recording stopped: the microphone and system audio were lost at 12:34. What was recorded is saved. Start a new recording to continue.")
    }

    func testStopMessageUsesLossMomentAndHours() {
        let m = SourceLossPolicy.stopMessage(for: loss(mic, 3600), saved: true)
        XCTAssertTrue(m.contains("lost at 1:00:00."), m)
        XCTAssertTrue(SourceLossPolicy.stopMessage(for: loss(mic, 0), saved: true).contains("lost at 0:00."))
    }

    func testStopMessageIsDeterministic() {
        XCTAssertEqual(SourceLossPolicy.stopMessage(for: loss(both, 5), saved: true), SourceLossPolicy.stopMessage(for: loss(both, 5), saved: true))
    }

    func testSleepStopMessage() {
        XCTAssertEqual(SourceLossPolicy.sleepStopMessage(atElapsed: 754, saved: true),
                       "Recording stopped: the Mac went to sleep at 12:34. What was recorded is saved. Start a new recording to continue.")
    }

    func testNotSavedMessagesDropTheSavedClaim() {
        let ns = SourceLossPolicy.notSavedSentence
        XCTAssertEqual(ns, "The recording could not be saved completely, check the recordings folder.")
        let cases: [(String, [String])] = [
            (SourceLossPolicy.stopMessage(for: loss(mic, 754), saved: false), ["the microphone was lost", "12:34"]),
            (SourceLossPolicy.stopMessage(for: loss([.systemAudio], 754), saved: false), ["system audio was lost", "12:34"]),
            (SourceLossPolicy.stopMessage(for: loss(both, 3600), saved: false), ["the microphone and system audio were lost", "1:00:00"]),
            (SourceLossPolicy.sleepStopMessage(atElapsed: 754, saved: false), ["the Mac went to sleep", "12:34"]),
            (SourceLossPolicy.message(for: .sourcesLost(loss(mic, 754)), saved: false), ["the microphone was lost", "12:34"]),
            (SourceLossPolicy.message(for: .systemSleep(atElapsed: 754), saved: false), ["went to sleep", "12:34"]),
        ]
        for (text, parts) in cases {
            XCTAssertTrue(text.contains(ns), text)
            XCTAssertFalse(text.contains("What was recorded is saved"), text)
            XCTAssertFalse(text.contains("saved."), text)
            for part in parts { XCTAssertTrue(text.contains(part), text) }
        }
    }

    func testSavedTrueKeepsOldTexts() {
        XCTAssertEqual(SourceLossPolicy.stopMessage(for: loss(mic, 754), saved: true), SourceLossPolicy.stopMessage(for: loss(mic, 754), saved: true))
        XCTAssertEqual(SourceLossPolicy.sleepStopMessage(atElapsed: 5, saved: true), SourceLossPolicy.sleepStopMessage(atElapsed: 5, saved: true))
        XCTAssertEqual(SourceLossPolicy.message(for: .systemSleep(atElapsed: 5), saved: true),
                       SourceLossPolicy.sleepStopMessage(atElapsed: 5, saved: true))
        XCTAssertTrue(SourceLossPolicy.message(for: .sourcesLost(loss(mic, 5)), saved: true).contains(SourceLossPolicy.savedSentence))
    }

    func testWriteErrorMessageIdenticalEitherWay() {
        XCTAssertEqual(SourceLossPolicy.message(for: .writeError, saved: false), SourceLossPolicy.message(for: .writeError, saved: true))
        XCTAssertEqual(SourceLossPolicy.message(for: .writeError, saved: false), SourceLossPolicy.writeErrorMessage)
    }

    func testFormatElapsed() {
        XCTAssertEqual(SourceLossPolicy.formatElapsed(0), "0:00")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(9), "0:09")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(59), "0:59")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(60), "1:00")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(754), "12:34")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(3599), "59:59")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(3600), "1:00:00")
        XCTAssertEqual(SourceLossPolicy.formatElapsed(3661), "1:01:01")
    }

    func testFormatElapsedAdversarialDoesNotCrash() {
        // Spec does not define these results; only require that they return.
        _ = SourceLossPolicy.formatElapsed(-5)
        _ = SourceLossPolicy.formatElapsed(.nan)
        _ = SourceLossPolicy.formatElapsed(.infinity)
        _ = SourceLossPolicy.formatElapsed(1e12)
    }

    // MARK: MixPlan

    func testMixPlanLongerTrackWins() {
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 96_000, micRate: 48_000, systemFrames: 240_000, systemRate: 48_000, targetRate: 48_000), 240_000)
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 240_000, micRate: 48_000, systemFrames: 96_000, systemRate: 48_000, targetRate: 48_000), 240_000)
    }

    func testMixPlanEqualLengthsUnchanged() {
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 48_000, micRate: 48_000, systemFrames: 48_000, systemRate: 48_000, targetRate: 48_000), 48_000)
    }

    func testMixPlanEmptyMicGivesSystemLength() {
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 0, micRate: 48_000, systemFrames: 144_000, systemRate: 48_000, targetRate: 48_000), 144_000)
    }

    func testMixPlanEmptySystemGivesMicLength() {
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 144_000, micRate: 48_000, systemFrames: 0, systemRate: 48_000, targetRate: 48_000), 144_000)
    }

    func testMixPlanBothEmptyIsZero() {
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 0, micRate: 48_000, systemFrames: 0, systemRate: 48_000, targetRate: 48_000), 0)
    }

    func testMixPlanResamplesMicToTarget() {
        // 16 kHz mic, 1 s = 16000 frames -> 48000 frames at 48 kHz; system 0.5 s.
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 16_000, micRate: 16_000, systemFrames: 24_000, systemRate: 48_000, targetRate: 48_000), 48_000)
        // 16 kHz mic shorter than system.
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 16_000, micRate: 16_000, systemFrames: 240_000, systemRate: 48_000, targetRate: 48_000), 240_000)
    }

    func testMixPlanNoOneTwentyPercentClamp() {
        // mic 1 s, system 60 s -> 60 s (old code clamped to 1.2x mic).
        XCTAssertEqual(MixPlan.outputFrames(micFrames: 48_000, micRate: 48_000, systemFrames: 48_000 * 60, systemRate: 48_000, targetRate: 48_000), 48_000 * 60)
    }

    func testMixPlanAdversarialRatesDoNotCrash() {
        // Result for invalid rates is unspecified; must not trap. Non-negative expected.
        let r = MixPlan.outputFrames(micFrames: 100, micRate: 0, systemFrames: 100, systemRate: 0, targetRate: 48_000)
        XCTAssertGreaterThanOrEqual(r, 0)
        let r2 = MixPlan.outputFrames(micFrames: -1, micRate: 48_000, systemFrames: 10, systemRate: 48_000, targetRate: 48_000)
        XCTAssertGreaterThanOrEqual(r2, 0)
    }

    // MARK: (types only)

    func testSystemOnlyResultCaseExists() {
        let u = URL(fileURLWithPath: "/tmp/a.caf")
        XCTAssertEqual(RecordingStopResult.savedSystemOnlyAfterMixFailure(u), .savedSystemOnlyAfterMixFailure(u))
        XCTAssertNotEqual(RecordingStopResult.savedSystemOnlyAfterMixFailure(u), .savedMicOnlyAfterMixFailure(u))
        XCTAssertNotEqual(StopFallbackDecision.useSystemOnly, .useMicOnly)
        XCTAssertNotEqual(StopFallbackDecision.useSystemOnly, .fail)
    }

    // MARK: notification policy

    func testNotifyForcedStopsWhenInBackground() {
        let reasons: [StopReason] = [.sourcesLost(loss(mic)), .systemSleep(atElapsed: 5)]
        for r in reasons {
            XCTAssertTrue(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: false, mainWindowVisible: true), "\(r)")
            XCTAssertTrue(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: true, mainWindowVisible: false), "\(r)")
            XCTAssertTrue(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: false, mainWindowVisible: false), "\(r)")
            XCTAssertFalse(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: true, mainWindowVisible: true), "\(r)")
        }
    }

    // MARK: decision outcomes

    func testDecisionHasOnlyIgnoreAndStop() {
        // No "start recording" action exists; every outcome is ignore or stop.
        let issues: [CaptureIssue] = [.sourcesLost(loss(both)), .writeError("e"), .willSleep(atElapsed: 1)]
        for phase in [RecordingPhase.idle, .starting, .recording, .stopping] {
            for issue in issues {
                switch SourceLossPolicy.decide(issue: issue, phase: phase, captured: both) {
                case .ignore, .stop: break
                }
            }
        }
    }

    // MARK: orphan regression

    func testForcedStopFolderWithHeaderOnlyMicAndSystemBytesIsKept() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let files: [(String, Int64)] = [("mic.caf", 4096), ("system.caf", 2_000_000)]
        for secs in [Double?.none, 0, 0.5, 5, 120] {
            let f = RecordingFolderInfo(
                name: "recording_forced",
                url: URL(fileURLWithPath: "/tmp/fake-root/recording_forced"),
                files: files.map { .init(name: $0.0, bytes: $0.1) },
                totalBytes: files.reduce(0) { $0 + $1.1 },
                newestModification: now.addingTimeInterval(-3600),
                audioSeconds: secs)
            XCTAssertNotEqual(OrphanPolicy.action(for: f), .deleteOutright, "secs \(String(describing: secs))")
        }
    }
}
