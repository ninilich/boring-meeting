import XCTest
import SwiftData
@testable import BoringMeeting

@MainActor
final class TranscriptionGateTests: XCTestCase {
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
        manager?.cancelBatch()
        manager = nil
        container = nil
    }

    private func makeMeeting() throws -> Meeting {
        let m = Meeting(audioFilePath: "nonexistent/\(UUID().uuidString).m4a")
        m.status = .notStarted
        container.mainContext.insert(m)
        try container.mainContext.save()
        return m
    }

    private func assertRefused(_ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        do {
            try body()
            XCTFail("expected recordingInProgress", file: file, line: line)
        } catch let e as TranscriptionManager.StartError {
            guard case .recordingInProgress = e else {
                return XCTFail("wrong error \(e)", file: file, line: line)
            }
            XCTAssertEqual(e.errorDescription, "Transcription is paused while a recording is in progress", file: file, line: line)
        } catch {
            XCTFail("wrong error type \(error)", file: file, line: line)
        }
    }

    private func assertUntouched(_ m: Meeting, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(m.status, .notStarted, file: file, line: line)
        XCTAssertFalse(manager.isRunning(for: m.id), file: file, line: line)
        XCTAssertEqual(manager.progress(for: m.id), 0, file: file, line: line)
    }

    // B1
    func testStartRefusedWhileBusy() throws {
        let m = try makeMeeting()
        manager.isCaptureBusy = true
        assertRefused { try manager.startTranscription(for: m, modelID: "none") }
        assertUntouched(m)
        XCTAssertFalse(manager.hasActiveWork)
    }

    // B2
    func testDualSourceRefusedWhileBusy() throws {
        let m = try makeMeeting()
        manager.isCaptureBusy = true
        assertRefused { try manager.startDualSourceTranscription(for: m, modelID: "none") }
        assertUntouched(m)
    }

    func testRetryRefusedWhileBusyKeepsState() throws {
        let m = try makeMeeting()
        m.status = .failed
        m.transcriptionError = "old error"
        try container.mainContext.save()
        manager.isCaptureBusy = true
        assertRefused { try manager.retryTranscription(for: m, modelID: "none") }
        XCTAssertEqual(m.status, .failed)
        XCTAssertEqual(m.transcriptionError, "old error")
        XCTAssertFalse(manager.isRunning(for: m.id))
        XCTAssertEqual(manager.progress(for: m.id), 0)
    }

    // B3: busy guard beats noAudioFile / modelNotInstalled
    func testBusyGuardTakesPrecedenceOverOtherErrors() throws {
        let m = try makeMeeting()
        manager.isCaptureBusy = true
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).caf")
        assertRefused { try manager.startTranscription(for: m, modelID: "no-such-model", audioURL: missing) }
        assertRefused { try manager.startTranscription(for: m, modelID: "") }
    }

    func testNotBusyDoesNotThrowRecordingInProgress() throws {
        let m = try makeMeeting()
        XCTAssertFalse(manager.isCaptureBusy)
        do {
            try manager.startTranscription(for: m, modelID: "none")
        } catch let e as TranscriptionManager.StartError {
            if case .recordingInProgress = e { XCTFail("must not be refused when idle") }
        } catch {}
    }

    func testRepeatedRefusalsAreStable() throws {
        let m = try makeMeeting()
        manager.isCaptureBusy = true
        for _ in 0..<3 {
            assertRefused { try manager.startTranscription(for: m, modelID: "none") }
        }
        assertUntouched(m)
    }

    func testRefusalClearsWhenBusyEnds() throws {
        let m = try makeMeeting()
        manager.isCaptureBusy = true
        assertRefused { try manager.startTranscription(for: m, modelID: "none") }
        manager.isCaptureBusy = false
        do {
            try manager.startTranscription(for: m, modelID: "none")
        } catch let e as TranscriptionManager.StartError {
            if case .recordingInProgress = e { XCTFail("still refused after busy cleared") }
        } catch {}
    }

    // B4
    func testBatchGateTruthTable() {
        typealias G = TranscriptionManager
        XCTAssertEqual(G.batchGate(isCancelled: true, captureBusy: true, hasRunningRun: true), .stop)
        XCTAssertEqual(G.batchGate(isCancelled: true, captureBusy: true, hasRunningRun: false), .stop)
        XCTAssertEqual(G.batchGate(isCancelled: true, captureBusy: false, hasRunningRun: true), .stop)
        XCTAssertEqual(G.batchGate(isCancelled: true, captureBusy: false, hasRunningRun: false), .stop)
        XCTAssertEqual(G.batchGate(isCancelled: false, captureBusy: true, hasRunningRun: true), .wait)
        XCTAssertEqual(G.batchGate(isCancelled: false, captureBusy: true, hasRunningRun: false), .wait)
        XCTAssertEqual(G.batchGate(isCancelled: false, captureBusy: false, hasRunningRun: true), .wait)
        XCTAssertEqual(G.batchGate(isCancelled: false, captureBusy: false, hasRunningRun: false), .start)
    }

    // B5 + B7
    func testEnqueueWhileBusyHoldsQueue() async throws {
        XCTAssertFalse(manager.hasActiveWork)
        let a = try makeMeeting()
        let b = try makeMeeting()
        manager.isCaptureBusy = true

        manager.enqueueTranscriptions(for: [a, b], modelID: "none")
        try await Task.sleep(nanoseconds: 600_000_000)  // several 200 ms gate polls

        XCTAssertEqual(manager.batchTotal, 2)
        XCTAssertEqual(manager.batchQueue.count, 2)
        XCTAssertEqual(manager.batchCompleted, 0)
        XCTAssertTrue(manager.hasActiveWork)
        for m in [a, b] {
            XCTAssertEqual(m.status, .notStarted)
            XCTAssertFalse(manager.isRunning(for: m.id))
        }

        manager.cancelBatch()
        XCTAssertTrue(manager.batchQueue.isEmpty)
        XCTAssertEqual(manager.batchTotal, 0)
        XCTAssertFalse(manager.hasActiveWork)
        manager.cancelBatch()
        XCTAssertTrue(manager.batchQueue.isEmpty)
        XCTAssertEqual(manager.batchTotal, 0)
        XCTAssertEqual(a.status, .notStarted)
    }

    // B9 core: held batch resumes automatically when the recording ends.
    func testHeldBatchResumesWhenCaptureBusyClears() async throws {
        let a = try makeMeeting()
        manager.isCaptureBusy = true
        manager.enqueueTranscriptions(for: [a], modelID: "none")
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(a.status, .notStarted, "must stay held while busy")
        XCTAssertEqual(manager.batchCompleted, 0)

        manager.isCaptureBusy = false

        let deadline = Date().addingTimeInterval(5)
        while a.status == .notStarted && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNotEqual(a.status, .notStarted, "batch did not resume")
        XCTAssertEqual(a.status, .failed)  // no model installed
        // End-of-batch reset (existing behavior): state returns to empty.
        let d2 = Date().addingTimeInterval(3)
        while manager.hasActiveWork && Date() < d2 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(manager.batchQueue.isEmpty)
        XCTAssertEqual(manager.batchTotal, 0)
        XCTAssertEqual(manager.batchCompleted, 0)
    }

    func testHasActiveWorkFalseInitiallyAndForEmptyEnqueue() {
        XCTAssertFalse(manager.hasActiveWork)
        manager.isCaptureBusy = true
        manager.enqueueTranscriptions(for: [], modelID: "none")
        XCTAssertFalse(manager.hasActiveWork)
    }

    func testCancelTranscriptionWorksWhileBusy() throws {
        let m = try makeMeeting()
        manager.isCaptureBusy = true
        manager.cancelTranscription(for: m)
        XCTAssertFalse(manager.isRunning(for: m.id))
    }
}
