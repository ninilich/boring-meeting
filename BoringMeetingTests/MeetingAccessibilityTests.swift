import XCTest
@testable import BoringMeeting

final class MeetingAccessibilityTests: XCTestCase {
    private let allStatuses: [TranscriptionStatus] = [.notStarted, .inProgress, .completed, .failed]
    private let allPhases: [RecordingPhase] = [.idle, .starting, .recording, .stopping]

    // MARK: statusText (D8)

    func testStatusTextNotQueued() {
        XCTAssertEqual(MeetingAccessibility.statusText(.completed, isQueued: false), "Transcribed")
        XCTAssertEqual(MeetingAccessibility.statusText(.inProgress, isQueued: false), "Transcribing")
        XCTAssertEqual(MeetingAccessibility.statusText(.failed, isQueued: false), "Transcription failed")
        XCTAssertEqual(MeetingAccessibility.statusText(.notStarted, isQueued: false), "Not transcribed")
    }

    func testStatusTextNeverEmptyForAnyCombination() {
        for s in allStatuses {
            for q in [false, true] {
                XCTAssertFalse(MeetingAccessibility.statusText(s, isQueued: q).isEmpty, "\(s) queued=\(q)")
            }
        }
    }

    // MARK: rowLabel (D8)

    private func label(_ title: String = "Standup", date: String = "Nov 19, 2026",
                       duration: String = "12:34", status: TranscriptionStatus = .completed,
                       queued: Bool = false) -> String {
        MeetingAccessibility.rowLabel(title: title, date: date, duration: duration, status: status, isQueued: queued)
    }

    func testRowLabelDiffersAcrossStatuses() {
        let labels = Set(allStatuses.map { label(status: $0) })
        XCTAssertEqual(labels.count, allStatuses.count)
    }

    func testRowLabelDiffersWhenQueuedForNotStarted() {
        XCTAssertNotEqual(label(status: .notStarted, queued: false), label(status: .notStarted, queued: true))
    }

    func testRowLabelVeryLongTitleKeptWhole() {
        let long = String(repeating: "a", count: 10_000)
        let l = label(long)
        XCTAssertTrue(l.contains(long))
        XCTAssertTrue(l.contains("12:34"))
        XCTAssertTrue(l.contains("Transcribed"))
    }

    func testRowLabelTitleWithEmoji() {
        let t = "Planning 🚀👨‍👩‍👧‍👦"
        let l = label(t)
        XCTAssertTrue(l.contains(t))
        XCTAssertTrue(l.contains("Transcribed"))
    }

    func testRowLabelTitleWithRTL() {
        let t = "اجتماع الفريق שלום"
        let l = label(t)
        XCTAssertTrue(l.contains(t))
        XCTAssertTrue(l.contains("12:34"))
        XCTAssertTrue(l.contains("Transcribed"))
    }

    // MARK: pinned format and precedence

    func testRowLabelExactFormat() {
        XCTAssertEqual(label(), "Standup, Nov 19, 2026, 12:34, Transcribed")
    }

    func testRowLabelExactPerStatusAndQueued() {
        let p = "Standup, Nov 19, 2026, 12:34, "
        XCTAssertEqual(label(status: .notStarted, queued: false), p + "Not transcribed")
        XCTAssertEqual(label(status: .notStarted, queued: true), p + "Queued")
        XCTAssertEqual(label(status: .inProgress, queued: false), p + "Transcribing")
        XCTAssertEqual(label(status: .inProgress, queued: true), p + "Transcribing")
        XCTAssertEqual(label(status: .completed, queued: false), p + "Transcribed")
        XCTAssertEqual(label(status: .completed, queued: true), p + "Transcribed")
        XCTAssertEqual(label(status: .failed, queued: false), p + "Transcription failed")
        XCTAssertEqual(label(status: .failed, queued: true), p + "Queued")
    }

    func testStatusTextPrecedence() {
        XCTAssertEqual(MeetingAccessibility.statusText(.failed, isQueued: true), "Queued")
        XCTAssertEqual(MeetingAccessibility.statusText(.inProgress, isQueued: true), "Transcribing")
        XCTAssertEqual(MeetingAccessibility.statusText(.completed, isQueued: true), "Transcribed")
        XCTAssertEqual(MeetingAccessibility.statusText(.notStarted, isQueued: true), "Queued")
        XCTAssertEqual(MeetingAccessibility.statusText(.notStarted, isQueued: false), "Not transcribed")
    }

    func testRowLabelEmptyTitleNoLeadingComma() {
        XCTAssertEqual(label(""), "Nov 19, 2026, 12:34, Transcribed")
    }

    func testRowLabelAllEmptyStrings() {
        XCTAssertEqual(label("", date: "", duration: "", status: .failed), "Transcription failed")
    }

    func testRowLabelTitleWithNewlinesPassesThrough() {
        XCTAssertEqual(label("Line one\nLine two\r\nLine three"),
                       "Line one\nLine two\r\nLine three, Nov 19, 2026, 12:34, Transcribed")
    }

    func testRowLabelTitleThatLooksLikeStatus() {
        XCTAssertEqual(label("Queued", status: .completed), "Queued, Nov 19, 2026, 12:34, Transcribed")
    }

    // MARK: recordingButtonValue (D9)

    func testRecordingButtonValueRecording() {
        XCTAssertEqual(MeetingAccessibility.recordingButtonValue(phase: .recording, elapsed: "05:12"), "Recording, 05:12")
    }

    func testRecordingButtonValueStarting() {
        XCTAssertEqual(MeetingAccessibility.recordingButtonValue(phase: .starting, elapsed: "00:00"), "Starting")
    }

    func testRecordingButtonValueStopping() {
        XCTAssertEqual(MeetingAccessibility.recordingButtonValue(phase: .stopping, elapsed: "05:12"), "Finishing recording")
    }

    func testRecordingButtonValueIdle() {
        XCTAssertEqual(MeetingAccessibility.recordingButtonValue(phase: .idle, elapsed: "00:00"), "Ready")
    }

    func testNonRecordingPhasesIgnoreElapsed() {
        for p in [RecordingPhase.idle, .starting, .stopping] {
            XCTAssertEqual(MeetingAccessibility.recordingButtonValue(phase: p, elapsed: "99:99"),
                           MeetingAccessibility.recordingButtonValue(phase: p, elapsed: ""), "\(p)")
        }
    }

    func testRecordingPhaseEmptyElapsedDoesNotCrash() {
        let v = MeetingAccessibility.recordingButtonValue(phase: .recording, elapsed: "")
        XCTAssertTrue(v.hasPrefix("Recording"))
    }

    func testRecordingValuesDistinctAcrossPhases() {
        let vals = Set(allPhases.map { MeetingAccessibility.recordingButtonValue(phase: $0, elapsed: "05:12") })
        XCTAssertEqual(vals.count, allPhases.count)
    }

}
