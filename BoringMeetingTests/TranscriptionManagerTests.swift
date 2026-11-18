import XCTest
import SwiftData
@testable import BoringMeeting

@MainActor
final class TranscriptionManagerTests: XCTestCase {
    private let sleepMessage = "Transcription was interrupted because the Mac went to sleep. Please try again."

    private var container: ModelContainer!
    private var manager: TranscriptionManager!

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: Meeting.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        manager = TranscriptionManager(modelContainer: container, modelManager: AIModelManager())
    }

    override func tearDownWithError() throws {
        manager = nil
        container = nil
    }

    // MARK: - Helpers

    private func makeMeeting(
        status: TranscriptionStatus,
        transcript: String = "",
        isTranscribed: Bool = false
    ) throws -> Meeting {
        let meeting = Meeting(audioFilePath: "nonexistent/\(UUID().uuidString).m4a")
        meeting.status = status
        meeting.transcript = transcript
        meeting.isTranscribed = isTranscribed
        container.mainContext.insert(meeting)
        try container.mainContext.save()
        return meeting
    }

    // MARK: - 1. S1 recovery

    func testSleepRecoveryFailsAllInProgressMeetings() throws {
        let a = try makeMeeting(status: .inProgress, isTranscribed: true)
        let b = try makeMeeting(status: .inProgress)

        manager.recoverSleepInterruptedTranscriptions()

        for m in [a, b] {
            XCTAssertEqual(m.status, .failed)
            XCTAssertEqual(m.transcriptionError, sleepMessage)
            XCTAssertFalse(m.isTranscribed)
        }
    }

    func testSleepRecoveryLeavesOtherMeetingsUntouched() throws {
        let done = try makeMeeting(status: .completed, transcript: "kept text", isTranscribed: true)
        let fresh = try makeMeeting(status: .notStarted)
        let failed = try makeMeeting(status: .failed)
        failed.transcriptionError = "other error"
        let active = try makeMeeting(status: .inProgress)

        manager.recoverSleepInterruptedTranscriptions()

        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(done.transcript, "kept text")
        XCTAssertTrue(done.isTranscribed)
        XCTAssertNil(done.transcriptionError)
        XCTAssertEqual(fresh.status, .notStarted)
        XCTAssertNil(fresh.transcriptionError)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.transcriptionError, "other error")
        XCTAssertEqual(active.status, .failed)
    }

    // MARK: - 2. S8 empty / idempotency

    func testSleepRecoveryWithNoMeetingsDoesNotCrash() {
        manager.recoverSleepInterruptedTranscriptions()
        manager.recoverSleepInterruptedTranscriptions()
        XCTAssertTrue(manager.batchQueue.isEmpty)
    }

    func testSleepRecoveryIsIdempotent() throws {
        let m = try makeMeeting(status: .inProgress)
        let done = try makeMeeting(status: .completed, transcript: "t", isTranscribed: true)

        manager.recoverSleepInterruptedTranscriptions()
        manager.recoverSleepInterruptedTranscriptions()

        XCTAssertEqual(m.status, .failed)
        XCTAssertEqual(m.transcriptionError, sleepMessage)
        XCTAssertFalse(m.isTranscribed)
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(done.transcript, "t")
    }

    // MARK: - 3. isRunning / progress

    func testNotRunningAndZeroProgressAfterRecovery() throws {
        let m = try makeMeeting(status: .inProgress)
        manager.recoverSleepInterruptedTranscriptions()
        XCTAssertFalse(manager.isRunning(for: m.id))
        XCTAssertEqual(manager.progress(for: m.id), 0)
    }

    func testUnknownMeetingIsNotRunningWithZeroProgress() {
        let id = UUID()
        XCTAssertFalse(manager.isRunning(for: id))
        XCTAssertEqual(manager.progress(for: id), 0)
    }

    // MARK: - 4. S7 batch state

    func testBatchStateEmptyAfterRecovery() throws {
        _ = try makeMeeting(status: .inProgress)
        manager.recoverSleepInterruptedTranscriptions()
        XCTAssertTrue(manager.batchQueue.isEmpty)
        XCTAssertEqual(manager.batchTotal, 0)
        XCTAssertEqual(manager.batchCompleted, 0)
    }

    func testCancelBatchIdempotentWithNoBatch() {
        manager.cancelBatch()
        manager.cancelBatch()
        XCTAssertTrue(manager.batchQueue.isEmpty)
        XCTAssertEqual(manager.batchTotal, 0)
        XCTAssertEqual(manager.batchCompleted, 0)
    }

    // MARK: - 5. S9 leftover state

    func testDeleteTranscriptionWorksOnSleepFailedMeeting() throws {
        let m = try makeMeeting(status: .inProgress)
        manager.recoverSleepInterruptedTranscriptions()
        XCTAssertEqual(m.status, .failed)

        manager.deleteTranscription(for: m)

        XCTAssertNotEqual(m.status, .failed)
        XCTAssertNotEqual(m.status, .inProgress)
        XCTAssertFalse(m.isTranscribed)
        XCTAssertEqual(m.transcript, "")
    }

    func testEnqueueEmptyDoesNotCrash() {
        manager.enqueueTranscriptions(for: [], modelID: "none")
        XCTAssertTrue(manager.batchQueue.isEmpty)
        XCTAssertEqual(manager.batchTotal, 0)
    }

    // MARK: - 6. S13 app restart recovery

    func testRestartRecoverySetsRestartMessageNotSleepMessage() throws {
        let m = try makeMeeting(status: .inProgress)

        manager.recoverInterruptedTranscriptions()

        XCTAssertEqual(m.status, .failed)
        let text = m.transcriptionError ?? ""
        XCTAssertTrue(text.lowercased().contains("restart"), "got: \(text)")
        XCTAssertNotEqual(text, sleepMessage)
        XCTAssertFalse(text.lowercased().contains("sleep"))
    }

    func testRestartRecoveryEmptyAndRepeated() throws {
        manager.recoverInterruptedTranscriptions()
        let done = try makeMeeting(status: .completed, transcript: "x", isTranscribed: true)
        manager.recoverInterruptedTranscriptions()
        manager.recoverInterruptedTranscriptions()
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(done.transcript, "x")
    }

    // MARK: - 7. decideApply truth table

    func testDecideApplyTruthTable() {
        let all: [TranscriptionStatus] = [.notStarted, .inProgress, .completed, .failed]
        for status in all {
            let current = TranscriptionManager.decideApply(isCurrentRun: true, meetingStatus: status)
            XCTAssertEqual(current, status == .inProgress ? .apply : .ignoreStale, "current/\(status)")
            let stale = TranscriptionManager.decideApply(isCurrentRun: false, meetingStatus: status)
            XCTAssertEqual(stale, .ignoreStale, "stale/\(status)")
        }
    }

    // MARK: - 8. runSpannedSleep

    func testRunSpannedSleepEqualElapsedIsFalse() {
        XCTAssertFalse(TranscriptionManager.runSpannedSleep(wallElapsed: 100, awakeElapsed: 100))
        XCTAssertFalse(TranscriptionManager.runSpannedSleep(wallElapsed: 0, awakeElapsed: 0))
    }

    func testRunSpannedSleepToleranceBoundary() {
        XCTAssertFalse(TranscriptionManager.runSpannedSleep(wallElapsed: 109.9, awakeElapsed: 100))
        // Exactly at tolerance: spec says strictly greater than tolerance.
        XCTAssertFalse(TranscriptionManager.runSpannedSleep(wallElapsed: 110, awakeElapsed: 100))
        XCTAssertTrue(TranscriptionManager.runSpannedSleep(wallElapsed: 110.1, awakeElapsed: 100))
    }

    func testRunSpannedSleepAwakeGreaterThanWallIsFalse() {
        XCTAssertFalse(TranscriptionManager.runSpannedSleep(wallElapsed: 50, awakeElapsed: 500))
    }

    func testRunSpannedSleepCustomTolerance() {
        XCTAssertTrue(TranscriptionManager.runSpannedSleep(wallElapsed: 105, awakeElapsed: 100, tolerance: 1))
        XCTAssertFalse(TranscriptionManager.runSpannedSleep(wallElapsed: 105, awakeElapsed: 100, tolerance: 60))
    }

    func testRunSpannedSleepLongSleep() {
        XCTAssertTrue(TranscriptionManager.runSpannedSleep(wallElapsed: 36_000, awakeElapsed: 30))
    }
}
