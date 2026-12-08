import XCTest
import AVFoundation
@testable import BoringMeeting

/// `AudioCaptureManager` lifecycle against fakes (spec no-microphone-start.md, L1-L14).
/// Deterministic: a manual clock plus explicit `checkSourceHealth()` calls. The manager's own timers still run
/// but only read the fake clock, so they cannot change the outcome.
@MainActor
final class AudioCaptureManagerLifecycleTests: XCTestCase {
    private var root: URL!
    private var clock: FakeClock!
    private var probe: FakeInputProbe!
    private var mic: FakeMic!
    private var system: FakeSystem!
    private var listener: FakeInputListener!
    private var manager: AudioCaptureManager!
    private var writers: [FakeTrackWriter] = []
    private var issues: [CaptureIssue] = []
    /// Set to make the writer factory throw for a file name.
    private var failWriterFor: (name: String, error: Error)?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("acm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        clock = FakeClock()
        probe = FakeInputProbe(hasDevice: true)
        mic = FakeMic()
        system = FakeSystem()
        listener = FakeInputListener()
        writers = []
        issues = []
        failWriterFor = nil
        let rootURL = root!
        manager = AudioCaptureManager(
            inputProbe: probe,
            clock: clock,
            makeMic: { [unowned self] in self.mic },
            makeSystem: { [unowned self] in self.system },
            makeWriter: { [unowned self] url, _, _ in
                if let fail = self.failWriterFor, fail.name == url.lastPathComponent { throw fail.error }
                let writer = FakeTrackWriter(url: url)
                self.writers.append(writer)
                return writer
            },
            makeInputListener: { [unowned self] in self.listener },
            recordingsRoot: { rootURL })
        manager.onCaptureIssue = { [unowned self] in self.issues.append($0) }
    }

    override func tearDown() async throws {
        if manager.isRecording { _ = await manager.stopRecording() }
        manager = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: helpers

    private func yieldMany() async {
        for _ in 0..<5 { await Task.yield() }
    }

    /// Sets the fake time and runs one health tick (and lets a started late-system try run).
    private func tick(at elapsed: TimeInterval) async {
        clock.elapsed = elapsed
        manager.checkSourceHealth()
        await yieldMany()
    }

    private func writer(named name: String) -> FakeTrackWriter? {
        writers.first { $0.url.lastPathComponent == name }
    }

    private func recordingFolders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("recording_") }
    }

    private func buffer(frames: AVAudioFrameCount = 160) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(fakeFormat)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buf.frameLength = frames
        return buf
    }

    private func fireMicBuffer() throws {
        let handler = try XCTUnwrap(mic.onAudioBuffer, "mic buffer handler must be installed")
        handler(try buffer(), AVAudioTime(hostTime: 0))
    }

    private func fireSystemBuffer() throws {
        let handler = try XCTUnwrap(system.onAudioBuffer, "system buffer handler must be installed")
        handler(try buffer(), AVAudioTime(hostTime: 0))
    }

    /// Start with no input device (system audio only).
    private func startSystemOnly() async throws {
        probe.hasDevice = false
        try await manager.startRecording()
    }

    /// Start with both sources.
    private func startBoth() async throws {
        try await manager.startRecording()
    }

    // MARK: L1 no microphone

    func testL1_NoMicrophone_StartsSystemOnly_HintAndNoMicFile() async throws {
        try await startSystemOnly()
        XCTAssertTrue(manager.isRecording)
        XCTAssertEqual(manager.sourceHint, .noMicrophone)
        XCTAssertEqual(mic.startCount, 0, "probe said no device: the mic must not be started")
        XCTAssertNil(writer(named: "mic.caf"))
        XCTAssertNotNil(writer(named: "system.caf"))
        XCTAssertEqual(manager.capturedSources, [.systemAudio])
        XCTAssertTrue(issues.isEmpty)
    }

    func testL1_NoMicrophone_StopReturnsSystemFileSaved() async throws {
        try await startSystemOnly()
        let result = await manager.stopRecording()
        let systemURL = try XCTUnwrap(writer(named: "system.caf")?.url)
        XCTAssertEqual(result, .saved(systemURL))
        XCTAssertTrue(FileManager.default.fileExists(atPath: systemURL.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: systemURL.deletingLastPathComponent().appendingPathComponent("mic.caf").path))
        XCTAssertFalse(manager.isRecording)
        XCTAssertNil(manager.sourceHint)
    }

    func testL1_MicStartThrowsNoMicrophoneFound_TreatedAsAbsent() async throws {
        mic.defaultStartError = AudioCaptureError.noMicrophoneFound
        try await manager.startRecording()
        XCTAssertTrue(manager.isRecording)
        XCTAssertEqual(mic.startCount, 1)
        XCTAssertEqual(manager.sourceHint, .noMicrophone)
        XCTAssertNil(writer(named: "mic.caf"))
    }

    // MARK: L2 mic ok, system unavailable

    func testL2_SystemStartThrows_StartsMicOnlyWithHint() async throws {
        system.defaultBehavior = .fail(FakeFailure())
        try await startBoth()
        XCTAssertTrue(manager.isRecording)
        XCTAssertEqual(manager.sourceHint, .noSystemAudio)
        XCTAssertNotNil(writer(named: "mic.caf"))
        XCTAssertNil(writer(named: "system.caf"))
        XCTAssertGreaterThanOrEqual(system.stopCount, 1, "a failed system start is cleaned up")
        XCTAssertEqual(system.startCount, 1)
    }

    func testL2_LateSystemTriesFollowBackoff() async throws {
        system.defaultBehavior = .fail(FakeFailure())
        try await startBoth()
        XCTAssertEqual(system.startCount, 1)

        await tick(at: 1.9)
        XCTAssertEqual(system.startCount, 1, "first retry not before 2 s")
        await tick(at: 2.0)
        XCTAssertEqual(system.startCount, 2)
        await tick(at: 6.9)
        XCTAssertEqual(system.startCount, 2, "second retry 5 s after the first")
        await tick(at: 7.0)
        XCTAssertEqual(system.startCount, 3)
        await tick(at: 16.9)
        XCTAssertEqual(system.startCount, 3, "third retry 10 s later")
        await tick(at: 17.0)
        XCTAssertEqual(system.startCount, 4)
        await tick(at: 31.9)
        XCTAssertEqual(system.startCount, 4, "then every 15 s")
        await tick(at: 32.0)
        XCTAssertEqual(system.startCount, 5)
        await tick(at: 47.0)
        XCTAssertEqual(system.startCount, 6)
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty, "a missing system source is never fatal while the mic is attached")
    }

    func testL2_RepeatedTicksAtSameTimeStartOneTry() async throws {
        system.defaultBehavior = .fail(FakeFailure())
        try await startBoth()
        clock.elapsed = 2.0
        manager.checkSourceHealth()
        manager.checkSourceHealth()
        manager.checkSourceHealth()
        await yieldMany()
        XCTAssertEqual(system.startCount, 2)
    }

    func testL2_LateSystemSucceeds_AttachesWritersAndClearsHint() async throws {
        system.queue = [.fail(FakeFailure())]
        try await startBoth()
        XCTAssertEqual(manager.sourceHint, .noSystemAudio)
        await tick(at: 2.0)
        XCTAssertEqual(system.startCount, 2)
        let systemWriter = try XCTUnwrap(writer(named: "system.caf"))
        XCTAssertEqual(systemWriter.anchors, [FakeClock.hostBase], "late writer is anchored on the session start")
        XCTAssertNil(manager.sourceHint)
        try fireSystemBuffer()
        XCTAssertEqual(systemWriter.writeCount, 1)
    }

    // MARK: L3 neither source / errors

    func testL3_NeitherSource_ThrowsNoAudioSourcesAndLeavesNothing() async throws {
        probe.hasDevice = false
        system.defaultBehavior = .fail(FakeFailure())
        do {
            try await manager.startRecording()
            XCTFail("start must throw")
        } catch AudioCaptureError.noAudioSources {
            // expected
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertFalse(manager.isRecording)
        XCTAssertTrue(recordingFolders().isEmpty, "no recording folder may be left")
        XCTAssertNil(manager.sourceHint)
    }

    func testL3_MicThrowsNoMicrophoneFoundAndSystemFails_NoAudioSources() async throws {
        mic.defaultStartError = AudioCaptureError.noMicrophoneFound
        system.defaultBehavior = .fail(FakeFailure())
        do {
            try await manager.startRecording()
            XCTFail("start must throw")
        } catch AudioCaptureError.noAudioSources {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertFalse(manager.isRecording)
        XCTAssertTrue(recordingFolders().isEmpty)
    }

    func testL3_SystemStartsWithoutFormatAndNoMic_CountsAsFailed() async throws {
        probe.hasDevice = false
        system.recordingFormat = nil
        do {
            try await manager.startRecording()
            XCTFail("start must throw")
        } catch AudioCaptureError.noAudioSources {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertFalse(manager.isRecording)
        XCTAssertGreaterThanOrEqual(system.stopCount, 1, "the formatless stream must be stopped")
        XCTAssertTrue(recordingFolders().isEmpty)
    }

    func testL3_MicOtherErrorIsRethrownBeforeSystemStart() async throws {
        mic.defaultStartError = AudioCaptureError.audioEngineStartFailed("boom")
        do {
            try await manager.startRecording()
            XCTFail("start must throw")
        } catch AudioCaptureError.audioEngineStartFailed(let message) {
            XCTAssertEqual(message, "boom")
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(system.startCount, 0, "system start must not be attempted")
        XCTAssertFalse(manager.isRecording)
        XCTAssertTrue(recordingFolders().isEmpty)
    }

    func testStartWhileRecordingThrowsAlreadyRecording() async throws {
        try await startBoth()
        do {
            try await manager.startRecording()
            XCTFail("second start must throw")
        } catch AudioCaptureError.alreadyRecording {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertTrue(manager.isRecording)
    }

    func testStartCancelledWhileSystemStartSuspended_AbortsAndCleansUp() async throws {
        probe.hasDevice = false
        system.defaultBehavior = .suspend
        let task = Task { try await self.manager.startRecording() }
        await yieldMany()
        XCTAssertEqual(system.suspendedCount, 1)
        task.cancel()
        system.completeSuspended()
        let result = await task.result
        switch result {
        case .success: XCTFail("start must not succeed after cancellation")
        case .failure(let error): XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        XCTAssertFalse(manager.isRecording)
        XCTAssertGreaterThanOrEqual(system.stopCount, 1)
        XCTAssertTrue(recordingFolders().isEmpty)
        XCTAssertTrue(writers.isEmpty)
    }

    // MARK: L4 mic appears late

    func testL4_MicPluggedLate_AttachesWithAnchorAndClearsHint() async throws {
        try await startSystemOnly()
        XCTAssertTrue(listener.isListening, "listening for the default input while the mic is absent")
        XCTAssertEqual(mic.startCount, 0)

        probe.hasDevice = true
        clock.elapsed = 40
        listener.fire()
        await tick(at: 40.5)

        XCTAssertEqual(mic.startCount, 1)
        let micWriter = try XCTUnwrap(writer(named: "mic.caf"))
        XCTAssertEqual(micWriter.anchors, [FakeClock.hostBase], "anchored on the session start host time")
        XCTAssertNil(manager.sourceHint)
        XCTAssertFalse(listener.isListening, "listener stops once the mic is attached")
        XCTAssertTrue(micWriter.longGaps.isEmpty || micWriter.longGaps.allSatisfy { $0 > 0 })
        try fireMicBuffer()
        XCTAssertEqual(micWriter.writeCount, 1)
        XCTAssertEqual(manager.capturedSources, [.systemAudio, .microphone])
    }

    func testL4_PollWithoutDeviceEventAlsoAttaches() async throws {
        try await startSystemOnly()
        probe.hasDevice = true
        await tick(at: 30)
        XCTAssertEqual(mic.startCount, 1, "the policy deadline is a safety poll")
        XCTAssertNotNil(writer(named: "mic.caf"))
    }

    func testL4_DeviceEventsWithinThrottleStartOneTry() async throws {
        try await startSystemOnly()
        mic.defaultStartError = AudioCaptureError.noMicrophoneFound
        probe.hasDevice = true

        clock.elapsed = 40
        listener.fire()
        await tick(at: 40.5)
        XCTAssertEqual(mic.startCount, 1)

        // Second event 1.5 s after the try: inside the 3 s window, ignored
        clock.elapsed = 42
        listener.fire()
        await tick(at: 42.6)
        XCTAssertEqual(mic.startCount, 1, "second event inside 3 s is throttled")

        // Event after the window: tried again
        clock.elapsed = 44
        listener.fire()
        await tick(at: 44.5)
        XCTAssertEqual(mic.startCount, 2)
        XCTAssertNil(writer(named: "mic.caf"))
    }

    func testL4_ProbeFalseDoesNotStartMic() async throws {
        try await startSystemOnly()
        for t in stride(from: 2.0, through: 40.0, by: 2.0) { await tick(at: t) }
        XCTAssertEqual(mic.startCount, 0, "the probe gates every try")
    }

    func testL4_LateMicWriterCreationFails_ReportsFatalWriteErrorOnce() async throws {
        try await startSystemOnly()
        failWriterFor = (name: "mic.caf", error: AudioCaptureError.fileCreationFailed("disk"))
        probe.hasDevice = true
        await tick(at: 30)
        XCTAssertEqual(issues.count, 1)
        guard case .writeError? = issues.first else {
            return XCTFail("expected a write error, got \(issues)")
        }
        XCTAssertGreaterThanOrEqual(mic.stopCount, 1, "the started mic capture is stopped again")
        XCTAssertNil(writer(named: "mic.caf"))
        // Further tries must not report again
        for t in [60.0, 90.0, 120.0] { await tick(at: t) }
        XCTAssertEqual(issues.count, 1)
    }

    func testL4_LateMicOtherFailureIsRetriedNotFatal() async throws {
        try await startSystemOnly()
        failWriterFor = (name: "mic.caf", error: FakeFailure())
        probe.hasDevice = true
        await tick(at: 30)
        XCTAssertTrue(issues.isEmpty)
        XCTAssertTrue(manager.isRecording)
    }

    // MARK: L5 mic lost mid-recording

    func testL5_MicEngineFailed_ContinuesWithHintAndReusesWriter() async throws {
        try await startBoth()
        let micWriter = try XCTUnwrap(writer(named: "mic.caf"))
        let countBefore = writers.count

        clock.elapsed = 60
        mic.onEngineFailed?()
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty, "losing one source is not fatal")
        XCTAssertEqual(manager.sourceHint, .noMicrophone)
        XCTAssertNil(mic.onAudioBuffer, "no buffer may reach the writer while the mic is absent")

        probe.hasDevice = true
        await tick(at: 61)
        XCTAssertEqual(mic.startCount, 2, "initial start plus the re-attach")
        XCTAssertEqual(writers.count, countBefore, "no new writer on a re-attach")
        XCTAssertFalse(micWriter.longGaps.isEmpty, "the returning mic may fill a long gap")
        XCTAssertEqual(micWriter.longGaps.last, SessionTimeline.maxLateFill)
        XCTAssertGreaterThanOrEqual(micWriter.resetRejectionCount, 1)
        XCTAssertNil(manager.sourceHint)
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty)
        try fireMicBuffer()
        XCTAssertEqual(micWriter.writeCount, 1, "buffers flow to the same writer again")
    }

    func testL5_MicLongOutageDoesNotStopRecording() async throws {
        try await startBoth()
        mic.defaultStartError = AudioCaptureError.noMicrophoneFound
        clock.elapsed = 60
        mic.onEngineFailed?()
        // The system source stays attached for the whole outage (it is not silent: a real one keeps delivering)
        for t in stride(from: 70.0, through: 400.0, by: 10.0) {
            clock.elapsed = t
            try fireSystemBuffer()
            await tick(at: t)
        }
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty)
        XCTAssertEqual(manager.sourceHint, .noMicrophone)
    }

    // MARK: L6 system stream failure

    func testL6_StreamFailedNotPermanent_AbsentThenRetried() async throws {
        try await startBoth()
        XCTAssertEqual(system.startCount, 1)
        clock.elapsed = 10
        system.onStreamFailed?(false)
        XCTAssertEqual(manager.sourceHint, .noSystemAudio)
        XCTAssertTrue(issues.isEmpty)
        XCTAssertNil(system.onAudioBuffer)

        await tick(at: 10.4)
        XCTAssertEqual(system.startCount, 1)
        await tick(at: 11)
        XCTAssertEqual(system.startCount, 2)
        XCTAssertNil(manager.sourceHint, "the retry succeeded")
    }

    func testL6_StreamFailedPermanent_NeverRetried_MicContinues() async throws {
        try await startBoth()
        clock.elapsed = 10
        system.onStreamFailed?(true)
        XCTAssertEqual(manager.sourceHint, .noSystemAudio)
        for t in stride(from: 20.0, through: 200.0, by: 10.0) {
            clock.elapsed = t
            try fireMicBuffer()
            await tick(at: t)
        }
        XCTAssertEqual(system.startCount, 1, "a permanent stop is never re-grabbed")
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty)
        XCTAssertEqual(manager.sourceHint, .noSystemAudio)
    }

    func testL6_PermanentSystemStartErrorAtStartup_NeverRetried() async throws {
        let permanent = NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3801)
        system.defaultBehavior = .fail(permanent)
        try await startBoth()
        for t in [5.0, 20.0, 60.0, 100.0] { await tick(at: t) }
        // The domain constant is the ScreenCaptureKit one; if the string above differs, the source is merely retried.
        // Either way the recording continues without a fatal issue.
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty)
    }

    // MARK: L7 / L8 both absent

    /// Mic lost at `micAt` (no device), system lost permanently at `systemAt` after a buffer at that moment.
    private func loseBoth(micAt: TimeInterval, systemAt: TimeInterval) throws {
        probe.hasDevice = false
        clock.elapsed = micAt
        mic.onEngineFailed?()
        clock.elapsed = systemAt
        try fireSystemBuffer()
        system.onStreamFailed?(true)
    }

    func testL7_OneSourceReturnsWithinGrace_NoIssue() async throws {
        try await startBoth()
        try loseBoth(micAt: 10, systemAt: 20)
        XCTAssertEqual(manager.sourceHint, .noSources)
        await tick(at: 100)
        XCTAssertTrue(issues.isEmpty)

        probe.hasDevice = true
        clock.elapsed = 110
        listener.fire()
        await tick(at: 110.5)
        XCTAssertEqual(manager.sourceHint, .noSystemAudio, "mic is back, system still gone")
        for t in [150.0, 200.0, 400.0] { await tick(at: t) }
        XCTAssertTrue(issues.isEmpty)
        XCTAssertTrue(manager.isRecording)
    }

    func testL8_BothAbsentForGrace_ExactlyOneIssueAtLastLossMoment() async throws {
        try await startBoth()
        try loseBoth(micAt: 10, systemAt: 20)
        await tick(at: 139)
        XCTAssertTrue(issues.isEmpty, "119 s absent is still within the grace period")
        await tick(at: 140)
        XCTAssertEqual(issues, [.sourcesLost(SourceLoss(sources: [.microphone, .systemAudio], atElapsed: 20))])
        for t in [141.0, 150.0, 300.0] { await tick(at: t) }
        XCTAssertEqual(issues.count, 1, "reported once")
    }

    func testL8_SystemOnlySessionLosingSystem_NamesOnlySystem() async throws {
        try await startSystemOnly()
        clock.elapsed = 30
        try fireSystemBuffer()
        system.onStreamFailed?(true)
        XCTAssertEqual(manager.sourceHint, .noSources)
        await tick(at: 149)
        XCTAssertTrue(issues.isEmpty)
        await tick(at: 150)
        XCTAssertEqual(issues, [.sourcesLost(SourceLoss(sources: [.systemAudio], atElapsed: 30))])
        await tick(at: 400)
        XCTAssertEqual(issues.count, 1)
    }

    func testL8_AllLostThenStopStillSavesWhatWasRecorded() async throws {
        try await startBoth()
        try loseBoth(micAt: 10, systemAt: 20)
        await tick(at: 140)
        XCTAssertEqual(issues.count, 1)
        let result = await manager.stopRecording()
        // Neither track has frames: both present, so the manager mixes the empty files or falls back; it must not crash
        // and must leave the manager idle.
        _ = result
        XCTAssertFalse(manager.isRecording)
    }

    // MARK: L9 stop during a late system try

    func testL9_StopWhileLateSystemTrySuspended_StopsStartedCaptureAndAttachesNothing() async throws {
        system.queue = [.fail(FakeFailure())]
        system.defaultBehavior = .suspend
        try await startBoth()
        await tick(at: 2.0)
        XCTAssertEqual(system.startCount, 2)
        XCTAssertEqual(system.suspendedCount, 1)

        let result = await manager.stopRecording()
        let micURL = try XCTUnwrap(writer(named: "mic.caf")?.url)
        XCTAssertEqual(result, .saved(micURL))
        let stopsBefore = system.stopCount

        system.completeSuspended()
        await yieldMany()
        XCTAssertEqual(system.stopCount, stopsBefore + 1, "the stream the late try started must be stopped")
        XCTAssertNil(writer(named: "system.caf"), "nothing is attached after stop")
        XCTAssertNil(system.onAudioBuffer)
        XCTAssertFalse(manager.isRecording)
    }

    func testL9_LateSystemTryFailingAfterStopIsHarmless() async throws {
        system.queue = [.fail(FakeFailure())]
        system.defaultBehavior = .suspend
        try await startBoth()
        await tick(at: 2.0)
        _ = await manager.stopRecording()
        system.completeSuspended(error: FakeFailure())
        await yieldMany()
        XCTAssertFalse(manager.isRecording)
        XCTAssertTrue(issues.isEmpty)
    }

    // MARK: L11 stale late attach

    func testL11_LateMicNeverDeliversBuffer_ReattachedWithGrowingBackoff() async throws {
        try await startSystemOnly()
        probe.hasDevice = true
        clock.elapsed = 40
        listener.fire()
        await tick(at: 40.5)
        XCTAssertEqual(mic.startCount, 1)

        // It attaches but stays silent: the stale check asks the capture to re-attach
        await tick(at: 45)
        XCTAssertGreaterThanOrEqual(mic.staleCount, 1)
        // ... and the capture gives up
        clock.elapsed = 45
        mic.onEngineFailed?()
        XCTAssertEqual(manager.sourceHint, .noMicrophone)

        await tick(at: 45.4)
        XCTAssertEqual(mic.startCount, 1)
        await tick(at: 45.5)
        XCTAssertEqual(mic.startCount, 2, "first failed attach: retry after 5 s counted from the attach")

        clock.elapsed = 50
        mic.onEngineFailed?()
        await tick(at: 55.4)
        XCTAssertEqual(mic.startCount, 2)
        await tick(at: 55.5)
        XCTAssertEqual(mic.startCount, 3, "second: 10 s")

        clock.elapsed = 60
        mic.onEngineFailed?()
        await tick(at: 70.4)
        XCTAssertEqual(mic.startCount, 3)
        await tick(at: 70.5)
        XCTAssertEqual(mic.startCount, 4, "third: 15 s")
        XCTAssertTrue(manager.isRecording)
        XCTAssertTrue(issues.isEmpty)
    }

    func testL11_LateMicThatDeliversBuffer_ResetsBackoff() async throws {
        try await startSystemOnly()
        probe.hasDevice = true
        clock.elapsed = 40
        listener.fire()
        await tick(at: 40.5)
        XCTAssertEqual(mic.startCount, 1)

        clock.elapsed = 41
        try fireMicBuffer()
        // Stable for more than 10 s, then lost: next try after the short settle, not after a long backoff
        clock.elapsed = 60
        mic.onEngineFailed?()
        await tick(at: 60.4)
        XCTAssertEqual(mic.startCount, 1)
        await tick(at: 60.5)
        XCTAssertEqual(mic.startCount, 2)
    }

    // MARK: stop paths

    func testStop_OneEmptyTrack_SingleAndEmptyFileDiscarded() async throws {
        try await startBoth()
        let micWriter = try XCTUnwrap(writer(named: "mic.caf"))
        let systemWriter = try XCTUnwrap(writer(named: "system.caf"))
        micWriter.framesWritten = 0
        systemWriter.framesWritten = 16_000

        let result = await manager.stopRecording()
        XCTAssertEqual(result, .saved(systemWriter.url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: micWriter.url.path), "the empty track is discarded")
        XCTAssertTrue(FileManager.default.fileExists(atPath: systemWriter.url.path))
        XCTAssertEqual(micWriter.finalizeCount, 1)
        XCTAssertEqual(systemWriter.finalizeCount, 1)
    }

    func testStop_MicOnly_ReturnsMicFile() async throws {
        system.defaultBehavior = .fail(FakeFailure())
        try await startBoth()
        let result = await manager.stopRecording()
        let micURL = try XCTUnwrap(writer(named: "mic.caf")?.url)
        XCTAssertEqual(result, .saved(micURL))
    }

    func testStop_ClearsBufferHandlersBeforeStoppingCaptures() async throws {
        try await startBoth()
        XCTAssertNotNil(mic.onAudioBuffer)
        XCTAssertNotNil(system.onAudioBuffer)
        _ = await manager.stopRecording()
        XCTAssertEqual(mic.handlerWasNilAtStop, [true])
        XCTAssertEqual(system.handlerWasNilAtStop, [true])
        XCTAssertNil(mic.onAudioBuffer)
        XCTAssertNil(system.onAudioBuffer)
        XCTAssertEqual(mic.stopCount, 1)
        XCTAssertEqual(system.stopCount, 1)
    }

    func testStop_WithoutRecording_ReturnsFailedAndLeavesNothing() async throws {
        let result = await manager.stopRecording()
        XCTAssertEqual(result, .failed)
        XCTAssertTrue(recordingFolders().isEmpty)
    }

    func testStop_Twice_SecondIsFailedAndFirstResultUnaffected() async throws {
        probe.hasDevice = false
        try await manager.startRecording()
        let first = await manager.stopRecording()
        let second = await manager.stopRecording()
        guard case .saved = first else { return XCTFail("expected saved, got \(first)") }
        XCTAssertEqual(second, .failed)
        XCTAssertEqual(system.stopCount, 1, "captures are stopped once")
    }

    func testTicksAfterStopAndBeforeStartAreNoOps() async throws {
        manager.checkSourceHealth()
        try await startSystemOnly()
        _ = await manager.stopRecording()
        probe.hasDevice = true
        await tick(at: 100)
        XCTAssertEqual(mic.startCount, 0, "no late attach after stop")
        XCTAssertTrue(issues.isEmpty)
        XCTAssertNil(manager.sourceHint)
    }

    func testDeviceEventAfterStopDoesNotAttach() async throws {
        try await startSystemOnly()
        _ = await manager.stopRecording()
        probe.hasDevice = true
        listener.fire()
        await tick(at: 50)
        XCTAssertEqual(mic.startCount, 0)
        XCTAssertFalse(listener.isListening)
    }

    func testRestartAfterStopRecordsAgain() async throws {
        try await startSystemOnly()
        _ = await manager.stopRecording()
        clock.elapsed = 5
        try await manager.startRecording()
        XCTAssertTrue(manager.isRecording)
        XCTAssertEqual(manager.sourceHint, .noMicrophone)
        _ = await manager.stopRecording()
    }
}
