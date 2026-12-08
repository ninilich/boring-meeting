import XCTest
@testable import BoringMeeting

final class SourceHintTests: XCTestCase {
    private let absent = SourceAvailability.State.absent(since: 0, retry: true)

    private func avail(mic: Bool, system: Bool) -> SourceAvailability {
        SourceAvailability(microphone: mic ? .attached : absent, systemAudio: system ? .attached : absent)
    }

    private func hint(recovering: Bool = false, since: TimeInterval? = nil, now: TimeInterval = 100,
                      mic: Bool = true, system: Bool = true, recording: Bool = true) -> SourceHint? {
        ReconnectHint.hint(recovering: recovering, recoveringSince: since, now: now,
                           availability: avail(mic: mic, system: system), phaseIsRecording: recording)
    }

    func testNothingWrongIsNil() {
        XCTAssertNil(hint())
    }

    func testNotRecordingIsAlwaysNil() {
        for mic in [true, false] {
            for system in [true, false] {
                for recovering in [true, false] {
                    XCTAssertNil(hint(recovering: recovering, since: 0, now: 100, mic: mic, system: system, recording: false))
                }
            }
        }
    }

    func testBothAbsentIsNoSources() {
        XCTAssertEqual(hint(mic: false, system: false), .noSources)
    }

    func testBothAbsentBeatsRecovering() {
        XCTAssertEqual(hint(recovering: true, since: 0, now: 100, mic: false, system: false), .noSources)
    }

    func testRecoveringLongerThanOneSecondIsReconnecting() {
        XCTAssertEqual(hint(recovering: true, since: 98, now: 100), .reconnecting)
        XCTAssertEqual(hint(recovering: true, since: 98, now: 100, mic: false), .reconnecting)
        XCTAssertEqual(hint(recovering: true, since: 98, now: 100, system: false), .reconnecting)
    }

    func testRecoveringBoundaryIsStrict() {
        XCTAssertNil(hint(recovering: true, since: 99, now: 100))
        XCTAssertEqual(hint(recovering: true, since: 99, now: 100.001), .reconnecting)
    }

    func testRecoveringShortWithMicAbsentIsNoMicrophone() {
        XCTAssertEqual(hint(recovering: true, since: 99.5, now: 100, mic: false), .noMicrophone)
        XCTAssertEqual(hint(recovering: true, since: 99, now: 100, mic: false), .noMicrophone)
    }

    func testRecoveringShortWithSystemAbsentIsNoSystemAudio() {
        XCTAssertEqual(hint(recovering: true, since: 99.5, now: 100, system: false), .noSystemAudio)
    }

    func testRecoveringShortAllAttachedIsNil() {
        XCTAssertNil(hint(recovering: true, since: 99.5, now: 100))
    }

    func testRecoveringWithoutSinceIsNotReconnecting() {
        XCTAssertNil(hint(recovering: true, since: nil, now: 100))
        XCTAssertEqual(hint(recovering: true, since: nil, now: 100, mic: false), .noMicrophone)
    }

    func testNotRecoveringIgnoresLongSince() {
        XCTAssertNil(hint(recovering: false, since: 0, now: 100))
    }

    func testMicAbsentIsNoMicrophoneImmediately() {
        XCTAssertEqual(hint(now: 0, mic: false), .noMicrophone)
    }

    func testSystemAbsentIsNoSystemAudioImmediately() {
        XCTAssertEqual(hint(now: 0, system: false), .noSystemAudio)
    }

    func testRepeatedCallsAreStable() {
        for _ in 0..<3 {
            XCTAssertEqual(hint(mic: false), .noMicrophone)
        }
    }

    func testNonFiniteTimesDoNotCrashAndDoNotShowReconnecting() {
        let values: [TimeInterval] = [.nan, .infinity, -.infinity]
        for v in values {
            XCTAssertNotEqual(hint(recovering: true, since: v, now: 100), .reconnecting)
            XCTAssertNotEqual(hint(recovering: true, since: 0, now: v), .reconnecting)
        }
        XCTAssertEqual(hint(recovering: true, since: .nan, now: .nan, mic: false), .noMicrophone)
    }

    func testExistingApiStillWorks() {
        XCTAssertTrue(ReconnectHint.shouldShow(recoveringSince: 0, now: 2))
        XCTAssertFalse(ReconnectHint.shouldShow(recoveringSince: 0, now: 1))
        XCTAssertTrue(ReconnectHint.isVisible(recovering: true, since: 0, now: 2, phaseIsRecording: true))
        XCTAssertEqual(ReconnectHint.caption(compact: false), "Reconnecting audio...")
        XCTAssertEqual(ReconnectHint.caption(compact: true), "Reconnecting...")
    }

    func testCaptionsFullAndCompact() {
        let table: [(SourceHint, String, String)] = [
            (.reconnecting, "Reconnecting audio...", "Reconnecting..."),
            (.noMicrophone, "No microphone, recording system audio", "No microphone"),
            (.noSystemAudio, "No system audio, recording microphone", "No system audio"),
            (.noSources, "No audio source, waiting...", "No audio"),
        ]
        for (h, full, compact) in table {
            XCTAssertEqual(ReconnectHint.caption(h, compact: false), full)
            XCTAssertEqual(ReconnectHint.caption(h, compact: true), compact)
        }
    }
}
