import Foundation
import AVFoundation
import Combine
import ScreenCaptureKit
import os

/// Manages dual audio recording (microphone + system audio)
/// Records to folder structure: recording_<timestamp>/mic.caf, system.caf, mixed.caf
@MainActor
class AudioCaptureManager: NSObject, ObservableObject {
    
    // MARK: - Published Properties
    
    /// Whether recording is currently active
    @Published var isRecording = false
    
    /// Current recording duration in seconds
    @Published var duration: TimeInterval = 0
    
    /// Microphone input level (0.0 - 1.0)
    @Published var inputLevel: Float = 0.0
    
    /// Error message if something goes wrong
    @Published var errorMessage: String?

    /// Status hint while the recording is not fully healthy (reconnecting, a source missing); nil otherwise
    @Published private(set) var sourceHint: SourceHint?

    // MARK: - Private Properties
    
    /// Microphone capture
    private var micCapture: MicCapturing?
    
    /// System audio capture
    private var systemCapture: SystemCapturing?
    
    /// Microphone file writer
    private var micWriter: TrackWriting?
    
    /// System audio file writer
    private var systemWriter: TrackWriting?
    
    /// Current recording folder URL
    private var recordingFolderURL: URL?
    
    /// Timer for tracking duration
    private var durationTimer: Timer?
    
    /// Recording start time
    private var startTime: Date?

    /// Callback for a fatal issue: a write error, or no source left for `AllLostPolicy.grace`.
    /// Losing one source is not reported (it is absent until it comes back). The owner decides and stops the recording.
    var onCaptureIssue: ((CaptureIssue) -> Void)?

    private var sourceHealthTimer: Timer?
    /// Written from the audio / ScreenCaptureKit queues on every buffer, read on the main actor by the health timer:
    /// lock-protected so the two never race (a lock plus a plain `Date` store: no allocation per buffer).
    /// `nil` while the source is absent (the stale check skips it).
    private let lastMicBufferAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private let lastSystemBufferAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
    /// True once a real buffer arrived since the last late attach (set only by the buffer callbacks, not by
    /// configuration or recovery events).
    private let micDelivered = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let systemDelivered = OSAllocatedUnfairLock<Bool>(initialState: false)
    /// Policy time when the last microphone try started (device events within 3 s of it are ignored).
    private var lastMicTryAt: TimeInterval?
    /// A device event asked for the next mic try (only such tries start the throttle window; deadline polls never do).
    private var micTryFromDeviceEvent = false
    /// The single pending re-check of a device event that arrived inside the throttle window.
    private var deferredDeviceEvent: Task<Void, Never>?
    private static let micTryThrottle: TimeInterval = 3
    /// Which sources are attached in this session; updated on every loss and attach.
    private var sourceAvailability = SourceAvailability(microphone: .attached, systemAudio: .attached)
    /// Once-flag: non-empty after the all-lost report. Sources reported as lost, with the moment (seconds since start) each went away. Reset per recording.
    private var reportedLoss: [CaptureSource: TimeInterval] = [:]
    private var didReportWriteError = false
    private let sourceDropoutTimeout: TimeInterval = 4.0

    /// Microphone re-attach in progress (the stale check is skipped while true)
    private var micRecovering = false
    private var micRecoveringSince: TimeInterval?
    /// When the microphone went away: the last buffer before the recovery started (first event or stale trigger)
    private var micLostAt: Date?

    /// System audio re-attach in progress (separate from the microphone; the stale check is skipped while true)
    private var systemRecovering = false
    private var systemRecoveringSince: TimeInterval?
    /// When system audio went away: the last buffer before the recovery started
    private var systemLostAt: Date?

    // MARK: Late attach

    /// Tells whether a default input device exists without creating an `AVAudioEngine`.
    private let inputProbe: InputDeviceProbe
    /// One policy per source: decides when an absent source is tried again. Driven by the health timer tick.
    private var micAttach = LateAttachPolicy(startAbsent: false)
    private var systemAttach = LateAttachPolicy(startAbsent: false)
    /// Default input device changes while the microphone is absent (the capture has its own listener while attached).
    private let inputListener: InputListening
    /// Bumped at every session start, stop and abort: an async system try that finishes with an older token stops its
    /// capture and attaches nothing.
    private var attachToken = 0
    /// Host-clock seconds when the first writer of the session started (the zero of the session timeline).
    private var sessionStartHost: TimeInterval?
    /// Sources that were attached at least once in this session (the all-lost report names only these).
    private var everAttached: Set<CaptureSource> = []
    /// Per source: the policy time of the last LATE attach. A loss before any real buffer arrived since then counts as
    /// a failed try, not as a stable attach.
    private var lateAttachRecord: [CaptureSource: TimeInterval] = [:]
    /// The policies' clock is seconds since this system uptime; it starts at `settle` so their first deadline is "now".
    private var attachClockBase: TimeInterval = 0
    private var attachNow: TimeInterval { clock.uptime - attachClockBase }

    // MARK: Injected dependencies (production defaults; tests pass fakes)

    private let clock: SessionClock
    private let makeMic: @MainActor () -> MicCapturing
    private let makeSystem: @MainActor () -> SystemCapturing
    private let writerFactory: (URL, Double, UInt32) throws -> TrackWriting
    private let recordingsRoot: () throws -> URL

    // MARK: - Initialization

    init(inputProbe: InputDeviceProbe = CoreAudioInputProbe(),
         clock: SessionClock = SystemSessionClock(),
         makeMic: @escaping @MainActor () -> MicCapturing = { MicrophoneCapture() },
         makeSystem: @escaping @MainActor () -> SystemCapturing = { SystemAudioCapture() },
         makeWriter: @escaping (URL, Double, UInt32) throws -> TrackWriting = {
             try AudioFileWriter(url: $0, sampleRate: $1, channels: $2)
         },
         makeInputListener: @escaping @MainActor () -> InputListening = { DefaultInputListener(watchesExtended: true) },
         recordingsRoot: @escaping () throws -> URL = { try AppSettings.ensureRecordingsRootExists() }) {
        self.inputProbe = inputProbe
        self.clock = clock
        self.makeMic = makeMic
        self.makeSystem = makeSystem
        self.writerFactory = makeWriter
        self.inputListener = makeInputListener()
        self.recordingsRoot = recordingsRoot
        super.init()
    }

    // MARK: - Public Methods
    
    /// Start recording from microphone and system audio
    func startRecording() async throws {
        guard !isRecording else {
            throw AudioCaptureError.alreadyRecording
        }

        do {
            try await performStart()
        } catch {
            abortStart()
            throw error
        }
    }

    /// Steps of a start attempt. Any throw is cleaned up by `abortStart()`.
    private func performStart() async throws {
        reportedLoss = [:]
        didReportWriteError = false
        sourceAvailability = SourceAvailability(microphone: .attached, systemAudio: .attached)
        attachToken += 1
        cancelDeferredDeviceEvent()
        attachClockBase = clock.uptime - LateAttachPolicy.settle
        everAttached = []
        lateAttachRecord = [:]
        lastMicTryAt = nil
        micTryFromDeviceEvent = false

        // Step 1: Create recording folder
        let folderURL = try createRecordingFolder()
        recordingFolderURL = folderURL
        // The zero of the session timeline: before any await, so a late track is not skewed by the start latency
        sessionStartHost = clock.hostSeconds

        // Both captures exist for the whole session, also the one that is not capturing (it may attach later).
        let mic = makeMic()
        micCapture = mic
        let system = makeSystem()
        systemCapture = system
        wireMicEvents(mic)
        wireSystemEvents(system)

        // Step 2: Start the microphone to get its format.
        // No input device is not fatal by itself: the recording may run on system audio only.
        let micProbe = inputProbe.hasDefaultInputDevice()
        var micStartError: Error?
        if micProbe {
            do {
                try mic.start()
            } catch {
                micStartError = error
            }
        }
        let micResult = StartSequence.micResult(probe: micProbe, startError: micStartError)
        let micError: Error? = micResult == .failed ? micStartError : nil
        if micResult == .failed, let micError {
            throw micError
        }

        var micFormat: AVAudioFormat?
        if micResult == .started {
            guard let format = mic.recordingFormat else {
                throw AudioCaptureError.invalidAudioFormat
            }
            micFormat = format
            // Clock origin: `sessionStartHost` (taken above, before any await) is the zero of the session timeline.
            // Late writers anchor to it. The first-attached mic writer starts right here, so its frame 0 is about the
            // same moment, and no mic audio is lost while the (possibly slow) system start below runs.
            try attachMicrophone(mic, format: format, folder: folderURL, late: false)
        } else {
            // Normal state, not an error: no mic.caf and no health monitoring until it attaches
            print("ℹ️ No microphone at start, continuing without it")
        }

        // Step 3: Try to start system audio (optional while a microphone is attached)
        var systemFormat: AVAudioFormat?
        var systemResult = SourceStartResult.started
        var systemStartError: Error?
        do {
            try await system.start()
            systemFormat = system.recordingFormat
        } catch {
            print("⚠️ System audio capture failed: \(error.localizedDescription)")
            if micResult == .started {
                print("📝 Recording microphone only. Grant Screen Recording permission in System Settings for system audio.")
            }
            systemResult = .failed
            systemStartError = error
            system.stop()
        }
        try Task.checkCancellation()

        // A system stream without a usable format cannot be the only source
        let gatedSystemResult = SystemStartGate.demote(mic: micResult, system: systemResult, hasFormat: systemFormat != nil)
        if gatedSystemResult != systemResult {
            systemResult = gatedSystemResult
            system.stop()
        }
        switch StartPlan.decide(mic: micResult, system: systemResult) {
        case .proceed: break
        case .failNoSources: throw AudioCaptureError.noAudioSources
        case .failMic: throw micError ?? AudioCaptureError.invalidAudioFormat
        }
        sourceAvailability = SourceAvailability(
            microphone: micResult == .started ? .attached : .absent(since: 0, retry: true),
            systemAudio: systemResult == .started ? .attached : .absent(since: 0, retry: true))
        everAttached = sourceAvailability.attached

        // Step 4: Create file writers and the audio callbacks (only for attached sources)
        if let systemFormat, systemResult == .started {
            try attachSystem(system, format: systemFormat, folder: folderURL, late: false)
        }

        configureSourceHealthMonitoring(micAvailable: micFormat != nil, systemAvailable: systemResult == .started)
        startLateAttach(micAttached: micFormat != nil, systemAttached: systemResult == .started,
                        systemStartError: systemStartError)

        // Step 5: Start duration timer
        startDurationTimer()

        isRecording = true
        updateReconnecting()
    }

    /// Release everything a failed or cancelled start attempt created.
    /// Deletes the attempt's folder when it holds no usable audio.
    private func abortStart() {
        stopLateAttach()
        micCapture?.onAudioBuffer = nil
        micCapture?.onConfigurationChanged = nil
        micCapture?.onEngineFailed = nil
        micCapture?.onRecoveryChanged = nil
        systemCapture?.onAudioBuffer = nil
        systemCapture?.onRecoveryChanged = nil
        systemCapture?.onStreamFailed = nil
        micCapture?.stop()
        resetRecoveryState()
        micCapture = nil
        systemCapture?.stop()
        systemCapture = nil
        WriterFinalizer.finalizeAll([micWriter, systemWriter])
        micWriter = nil
        systemWriter = nil
        durationTimer?.invalidate()
        durationTimer = nil
        sourceHealthTimer?.invalidate()
        sourceHealthTimer = nil
        isRecording = false
        updateReconnecting()
        inputLevel = 0.0

        if let folderURL = recordingFolderURL {
            discardFolderIfUnusable(folderURL)
        }
        recordingFolderURL = nil
    }

    /// Removes the folder when it holds no usable audio (all files tiny or none).
    private func discardFolderIfUnusable(_ folderURL: URL) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folderURL.path)) ?? []
        let entries: [(name: String, bytes: Int64)] = names.map { name in
            let attrs = try? fm.attributesOfItem(atPath: folderURL.appendingPathComponent(name).path)
            return (name, (attrs?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        if RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: entries) {
            try? fm.removeItem(at: folderURL)
        }
    }

    /// Stop recording, mix audio files, and report which file to save
    func stopRecording() async -> RecordingStopResult {
        guard isRecording else { return .failed }

        // Nothing may attach or start from here on (also cancels an in-flight try)
        stopLateAttach()

        // Stop duration timer
        durationTimer?.invalidate()
        durationTimer = nil
        sourceHealthTimer?.invalidate()
        sourceHealthTimer = nil

        // Stop captures (this also cancels any pending re-attach)
        // No buffer may reach a writer once it is finalized
        micCapture?.onAudioBuffer = nil
        systemCapture?.onAudioBuffer = nil
        micCapture?.onRecoveryChanged = nil
        micCapture?.stop()
        micCapture = nil
        resetRecoveryState()

        systemCapture?.onRecoveryChanged = nil
        systemCapture?.onStreamFailed = nil
        systemCapture?.stop()
        systemCapture = nil

        // Finalize both files independently: a failure of one must not skip the other
        WriterFinalizer.finalizeAll([micWriter, systemWriter])
        let fm = FileManager.default
        func bytes(_ url: URL) -> Int64 {
            ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        let folder = recordingFolderURL
        let micURL = folder?.appendingPathComponent("mic.caf")
        let systemURL = folder?.appendingPathComponent("system.caf")
        // A track exists only if its writer was created (a mic that never attached has no mic.caf)
        let micInfo: TrackInfo? = micWriter.flatMap { w in micURL.map { TrackInfo(bytes: bytes($0), frames: w.framesWritten) } }
        let systemInfo: TrackInfo? = systemWriter.flatMap { w in systemURL.map { TrackInfo(bytes: bytes($0), frames: w.framesWritten) } }
        micWriter = nil
        systemWriter = nil
        
        isRecording = false
        updateReconnecting()
        inputLevel = 0.0
        
        guard let folderURL = recordingFolderURL, let micURL, let systemURL else {
            return .failed
        }

        reportedLoss = [:]
        didReportWriteError = false
        
        switch StopTrackPlan.plan(mic: micInfo, system: systemInfo) {
        case .none:
            discardFolderIfUnusable(folderURL)
            recordingFolderURL = nil
            return .failed
        case .single(let source, let discard):
            if let discard {
                try? fm.removeItem(at: discard == .microphone ? micURL : systemURL)
            }
            recordingFolderURL = nil
            print("📝 Using \(source == .microphone ? "microphone" : "system audio") recording only")
            return .saved(source == .microphone ? micURL : systemURL)
        case .mix:
            let mixedURL = folderURL.appendingPathComponent("mixed.caf")
            var mixSucceeded = false
            do {
                try await AudioMixer.mix(
                    micURL: micURL,
                    systemURL: systemURL,
                    outputURL: mixedURL,
                    micGain: 0.5,
                    systemGain: 0.5
                )
                mixSucceeded = true
            } catch {
                errorMessage = "Failed to mix audio: \(error.localizedDescription)"
                print("❌ \(errorMessage ?? "")")
            }
            
            recordingFolderURL = nil
            switch StopFallback.decide(mixSucceeded: mixSucceeded, micBytes: micInfo?.bytes ?? 0, systemBytes: systemInfo?.bytes ?? 0) {
            case .useNormalFile: return .saved(mixedURL)
            case .useMicOnly: return .savedMicOnlyAfterMixFailure(micURL)
            case .useSystemOnly: return .savedSystemOnlyAfterMixFailure(systemURL)
            case .fail: return .failed
            }
        }
    }
    
    // MARK: - Sources that come and go

    /// Callbacks that do not depend on a writer: set once per session, also for a capture that is not running yet.
    private func wireMicEvents(_ mic: MicCapturing) {
        mic.onConfigurationChanged = { [weak self] in
            guard let self else { return }
            self.lastMicBufferAt.withLock { $0 = self.clock.now }
            self.micLostAt = nil
        }

        // Re-attach gave up: the microphone is absent until a late attach brings it back.
        mic.onEngineFailed = { [weak self] in
            guard let self else { return }
            let lostAt = self.micLostAt ?? self.clock.now
            let delivered = self.deliveredSinceLateAttach(.microphone)
            self.setMicRecovering(false)
            self.sourceLost(.microphone, at: lostAt, retry: true, delivered: delivered)
            self.micLostAt = nil
        }

        mic.onRecoveryChanged = { [weak self] recovering in
            self?.setMicRecovering(recovering)
        }
    }

    private func wireSystemEvents(_ system: SystemCapturing) {
        // Re-attach gave up: system audio is absent; `permanent` (the user stopped sharing) is never retried.
        system.onStreamFailed = { [weak self] permanent in
            guard let self else { return }
            let lostAt = self.systemLostAt ?? self.lastSystemBufferAt.withLock { $0 } ?? self.clock.now
            let delivered = self.deliveredSinceLateAttach(.systemAudio)
            self.setSystemRecovering(false)
            self.sourceLost(.systemAudio, at: lostAt, retry: !permanent, delivered: delivered)
            self.systemLostAt = nil
        }

        system.onRecoveryChanged = { [weak self] recovering in
            self?.setSystemRecovering(recovering)
        }
    }

    /// Creates a writer (callbacks wired) for a source's file. Not started.
    private func makeWriter(url: URL, format: AVAudioFormat, source: CaptureSource) throws -> TrackWriting {
        let writer = try writerFactory(url, format.sampleRate, format.channelCount)
        writer.onWriteError = { [weak self] error in
            Task { @MainActor in
                self?.reportWriteError(error)
            }
        }
        if source == .microphone {
            let token = attachToken
            // A format we cannot write is an absent microphone (retried), not a storage problem.
            writer.onFormatRejected = { [weak self] spec in
                Task { @MainActor in
                    // A late report of an old writer must not touch a newer session
                    guard let self, token == self.attachToken, self.isRecording,
                          self.sourceAvailability.state(.microphone) == .attached else { return }
                    print("❌ Mic format rejected (\(spec.sampleRate)Hz, \(spec.channels)ch)")
                    self.micCapture?.stop()
                    self.sourceLost(.microphone, at: self.clock.now, retry: true)
                }
            }
        }
        return writer
    }

    /// Creates the writer on first attach (a late one is aligned on the session timeline) or reuses the existing one
    /// (its long-gap allowance was armed BEFORE the capture started, see the attempt functions), then routes the capture's buffers to it.
    private func attachMicrophone(_ mic: MicCapturing, format: AVAudioFormat, folder: URL, late: Bool) throws {
        let writer: TrackWriting
        if let existing = micWriter {
            writer = existing
            writer.resetFormatRejection()
        } else {
            writer = try makeWriter(url: folder.appendingPathComponent("mic.caf"), format: format, source: .microphone)
            try writer.start()
            if late, let sessionStartHost { writer.anchor(sessionStartHost: sessionStartHost) }
            micWriter = writer
        }
        let micClock = lastMicBufferAt
        let delivered = micDelivered
        let clock = self.clock
        mic.onAudioBuffer = { [weak self, weak writer, weak mic] buffer, time in
            micClock.withLock { $0 = clock.now }
            delivered.withLock { $0 = true }
            writer?.write(buffer, at: time)

            Task { @MainActor in
                if let self, self.isRecording, let mic { self.inputLevel = mic.inputLevel }
            }
        }
    }

    private func attachSystem(_ system: SystemCapturing, format: AVAudioFormat, folder: URL, late: Bool) throws {
        let writer: TrackWriting
        if let existing = systemWriter {
            writer = existing
        } else {
            writer = try makeWriter(url: folder.appendingPathComponent("system.caf"), format: format, source: .systemAudio)
            try writer.start()
            if late, let sessionStartHost { writer.anchor(sessionStartHost: sessionStartHost) }
            systemWriter = writer
        }
        let systemClock = lastSystemBufferAt
        let delivered = systemDelivered
        let clock = self.clock
        system.onAudioBuffer = { [weak writer] buffer, time in
            systemClock.withLock { $0 = clock.now }
            delivered.withLock { $0 = true }
            writer?.write(buffer, at: time)
        }
    }

    /// Sets up one policy per source for the session. A source that is absent now counts the start as its first try.
    private func startLateAttach(micAttached: Bool, systemAttached: Bool, systemStartError: Error?) {
        micAttach = micAttached ? LateAttachPolicy(startAbsent: false) : .startedAbsent(attemptedAt: attachNow)
        systemAttach = systemAttached ? LateAttachPolicy(startAbsent: false) : .startedAbsent(attemptedAt: attachNow)
        if !micAttached {
            startInputListener()
        }
        if !systemAttached {
            if let systemStartError, Self.isPermanent(systemStartError) {
                _ = systemAttach.sourceLost(now: attachNow, retry: false)
            }
        }
    }

    /// Nothing attaches after this: policies stopped, listener removed, in-flight tries invalidated.
    private func stopLateAttach() {
        attachToken += 1
        _ = micAttach.stop()
        _ = systemAttach.stop()
        inputListener.stop()
        inputListener.onChange = nil
        cancelDeferredDeviceEvent()
    }

    /// The user or the system ended capture on purpose (SCStream codes that are never retried).
    private static func isPermanent(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SCStreamErrorDomain else { return false }
        return !SystemRestartPolicy.isRestartable(code: nsError.code)
    }

    private func startInputListener() {
        guard !inputListener.isListening else { return }
        inputListener.onChange = { [weak self] in
            guard let self, self.isRecording else { return }
            // A flapping default input (Bluetooth profile switch) must not start an engine every 0.5 s;
            // the policy deadline poll still runs
            guard DeviceEventThrottle.shouldTry(now: self.attachNow, lastTry: self.lastMicTryAt,
                                                minInterval: Self.micTryThrottle) else {
                self.scheduleDeferredDeviceEvent()
                return
            }
            self.requestDeviceEventTry()
        }
        inputListener.start()
    }

    /// A device event inside the throttle window is not lost: one re-check runs when the window has passed
    /// (the data source switch of a plugged headset can land right after the first event).
    private func scheduleDeferredDeviceEvent() {
        guard deferredDeviceEvent == nil else { return }
        let remaining = Self.micTryThrottle - (lastMicTryAt.map { attachNow - $0 } ?? 0)
        let delay = max(remaining, 0) + 0.1
        let token = attachToken
        deferredDeviceEvent = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, token == self.attachToken else { return }
            self.deferredDeviceEvent = nil
            guard self.isRecording else { return }
            self.requestDeviceEventTry()
        }
    }

    /// Asks the policy for a try after a device event. Without a scheduled try the flag stays off, so a later
    /// deadline-poll try does not start the throttle window.
    private func requestDeviceEventTry() {
        micTryFromDeviceEvent = true
        if micAttach.deviceEvent(now: attachNow) == .none {
            micTryFromDeviceEvent = false
        }
    }

    private func cancelDeferredDeviceEvent() {
        deferredDeviceEvent?.cancel()
        deferredDeviceEvent = nil
    }

    /// False only for a source that attached late and has not delivered a single buffer since (real buffers only).
    private func deliveredSinceLateAttach(_ source: CaptureSource) -> Bool {
        guard lateAttachRecord[source] != nil else { return true }
        return source == .microphone ? micDelivered.withLock { $0 } : systemDelivered.withLock { $0 }
    }

    private func applyPolicyLoss(_ source: CaptureSource, retry: Bool, now: TimeInterval) {
        switch source {
        case .microphone: _ = micAttach.sourceLost(now: now, retry: retry)
        case .systemAudio: _ = systemAttach.sourceLost(now: now, retry: retry)
        }
    }

    /// A source went away (re-attach gave up, format rejected, stream ended). Never fatal by itself:
    /// it becomes absent and the late attach takes over (unless `retry` is false).
    /// `delivered` must be read before the recovery flag is cleared (that refreshes the health clock); nil reads it here.
    private func sourceLost(_ source: CaptureSource, at date: Date, retry: Bool, delivered: Bool? = nil) {
        guard isRecording else { return }
        let delivered = delivered ?? deliveredSinceLateAttach(source)
        let atElapsed = elapsed(at: date)
        print("⚠️ Audio source absent: \(source) at \(String(format: "%.1f", atElapsed))s (retry: \(retry))")
        sourceAvailability.markAbsent(source, at: atElapsed, retry: retry)
        // Policy time of the loss: a late attach that never delivered a buffer counts as a failed try (backoff grows)
        let policyNow = LossBookkeeping.policyTime(delivered: delivered, recordPolicyTime: lateAttachRecord[source],
                                                   now: attachNow)
        lateAttachRecord[source] = nil
        // No stale buffer may reach the writer or refresh the health clock while the source is absent
        switch source {
        case .microphone:
            micCapture?.onAudioBuffer = nil
            lastMicBufferAt.withLock { $0 = nil }
            inputLevel = 0.0
            startInputListener()
        case .systemAudio:
            systemCapture?.onAudioBuffer = nil
            lastSystemBufferAt.withLock { $0 = nil }
        }
        applyPolicyLoss(source, retry: retry, now: policyNow)
        updateReconnecting()
    }

    private func sourceAttached(_ source: CaptureSource) {
        print("✅ Audio source attached: \(source)")
        sourceAvailability.markAttached(source)
        everAttached.insert(source)
        let attachedClock = clock.now
        lateAttachRecord[source] = attachNow
        switch source {
        case .microphone:
            lastMicBufferAt.withLock { $0 = attachedClock }
            micLostAt = nil
            inputListener.stop()
            inputListener.onChange = nil
            cancelDeferredDeviceEvent()
        case .systemAudio:
            lastSystemBufferAt.withLock { $0 = attachedClock }
            systemLostAt = nil
        }
        updateReconnecting()
    }

    /// Called on every health tick: starts a try for a source whose deadline is due.
    private func driveLateAttach() {
        if micAttach.deadlineReached(now: attachNow) == .tryNow {
            attemptMicrophoneAttach()
        }
        // Never overlap an SCK start with the capture's own recovery
        if !systemRecovering, systemAttach.deadlineReached(now: attachNow) == .tryNow {
            attemptSystemAttach()
        }
    }

    /// A writer that cannot be created on a late attach (disk full, folder gone) is a storage problem, fatal like any
    /// write error. Any other failure (device, format) is retried like any failed try.
    private func reportIfStorageFailure(_ error: Error) {
        guard case AudioCaptureError.fileCreationFailed = error else { return }
        reportWriteError(error)
    }

    /// Synchronous: `MicrophoneCapture.start()` is, so no completion can arrive after a stop.
    private func attemptMicrophoneAttach() {
        let probe = inputProbe.hasDefaultInputDevice()
        print("🎙️ Microphone late attach try: input device probe \(probe ? "found a device" : "found no device")"
              + (micTryFromDeviceEvent ? " (device event)" : ""))
        guard let mic = micCapture, let folder = recordingFolderURL, probe else {
            if micTryFromDeviceEvent {
                lastMicTryAt = attachNow
                micTryFromDeviceEvent = false
            }
            _ = micAttach.tryFinished(success: false, now: attachNow)
            return
        }
        // Armed before the capture starts: a returning source's first buffer may fill a long gap. It stays armed
        // if this try fails (the next try arms it again; only a timed buffer of a later attach consumes it).
        micWriter?.allowLongGap(upTo: SessionTimeline.maxLateFill)
        mic.onAudioBuffer = nil
        if micTryFromDeviceEvent {
            lastMicTryAt = attachNow
            micTryFromDeviceEvent = false
        }
        // Reset before the callback can be installed, so an early real buffer is never erased
        micDelivered.withLock { $0 = false }
        do {
            try mic.start()
            guard let format = mic.recordingFormat else { throw AudioCaptureError.invalidAudioFormat }
            try attachMicrophone(mic, format: format, folder: folder, late: true)
        } catch {
            mic.stop()
            print("⚠️ Microphone late attach failed: \(error.localizedDescription)")
            reportIfStorageFailure(error)
            _ = micAttach.tryFinished(success: false, now: attachNow)
            return
        }
        if micAttach.tryFinished(success: true, now: attachNow) == .stopStartedCapture {
            mic.stop()
            return
        }
        print("🎙️ Microphone late attach succeeded")
        sourceAttached(.microphone)
    }

    private func attemptSystemAttach() {
        guard let system = systemCapture else {
            _ = systemAttach.tryFinished(success: false, now: attachNow)
            return
        }
        let token = attachToken
        systemWriter?.allowLongGap(upTo: SessionTimeline.maxLateFill)
        system.onAudioBuffer = nil
        systemDelivered.withLock { $0 = false }
        Task { @MainActor [weak self] in
            var failure: Error?
            do {
                try await system.start()
            } catch {
                failure = error
            }
            guard let self else {
                system.stop()
                return
            }
            self.systemAttachFinished(system, token: token, failure: failure)
        }
    }

    private func systemAttachFinished(_ system: SystemCapturing, token: Int, failure: Error?) {
        // Stopped, cancelled or a newer session: the stream it just started must not stay alive, nothing is attached
        guard token == attachToken, isRecording, system === systemCapture else {
            system.stop()
            return
        }
        if let failure {
            print("⚠️ System audio late attach failed: \(failure.localizedDescription)")
            _ = systemAttach.tryFinished(success: false, now: attachNow)
            if Self.isPermanent(failure) {
                _ = systemAttach.sourceLost(now: attachNow, retry: false)
            }
            return
        }
        do {
            guard let format = system.recordingFormat, let folder = recordingFolderURL else {
                throw AudioCaptureError.invalidAudioFormat
            }
            try attachSystem(system, format: format, folder: folder, late: true)
        } catch {
            system.stop()
            print("⚠️ System audio late attach failed: \(error.localizedDescription)")
            reportIfStorageFailure(error)
            _ = systemAttach.tryFinished(success: false, now: attachNow)
            return
        }
        if systemAttach.tryFinished(success: true, now: attachNow) == .stopStartedCapture {
            system.stop()
            return
        }
        sourceAttached(.systemAudio)
    }

    // MARK: - Private Methods
    
    /// Create recording folder with timestamp
    private func createRecordingFolder() throws -> URL {
        let recordingsRootURL = try recordingsRoot()
        
        // Generate folder name with timestamp
        let timestamp = ISO8601DateFormatter().string(from: clock.now).replacingOccurrences(of: ":", with: "-")
        let folderName = "recording_\(timestamp)"
        let folderURL = recordingsRootURL.appendingPathComponent(folderName)
        
        // Create recording folder
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        
        return folderURL
    }
    
    /// Start timer for tracking duration
    private func startDurationTimer() {
        let recordingStart = clock.now
        startTime = recordingStart
        duration = 0
        
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in
                self.duration = self.clock.now.timeIntervalSince(recordingStart)
            }
        }
    }

    private func configureSourceHealthMonitoring(micAvailable: Bool, systemAvailable: Bool) {
        let now = clock.now
        lastMicBufferAt.withLock { $0 = micAvailable ? now : nil }
        lastSystemBufferAt.withLock { $0 = systemAvailable ? now : nil }

        sourceHealthTimer?.invalidate()
        sourceHealthTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in
                self.checkSourceHealth()
            }
        }
    }

    private func setMicRecovering(_ recovering: Bool) {
        guard recovering != micRecovering else { return }
        micRecovering = recovering
        micRecoveringSince = recovering ? clock.uptime : nil
        if recovering {
            micLostAt = lastMicBufferAt.withLock { $0 } ?? clock.now
        } else {
            // micLostAt stays: `onEngineFailed` follows the "not recovering" report and reads it
            lastMicBufferAt.withLock { $0 = clock.now }
        }
        updateReconnecting()
    }

    private func setSystemRecovering(_ recovering: Bool) {
        guard recovering != systemRecovering else { return }
        systemRecovering = recovering
        systemRecoveringSince = recovering ? clock.uptime : nil
        if recovering {
            systemLostAt = lastSystemBufferAt.withLock { $0 } ?? clock.now
        } else {
            systemLostAt = nil
            lastSystemBufferAt.withLock { $0 = clock.now }
        }
        updateReconnecting()
    }

    private func resetRecoveryState() {
        micRecovering = false
        micRecoveringSince = nil
        micLostAt = nil
        systemRecovering = false
        systemRecoveringSince = nil
        systemLostAt = nil
        updateReconnecting()
    }

    private func updateReconnecting() {
        // Either source recovering drives the hint; the earlier start counts. A source that is not captured never does.
        let recovering = micRecovering || systemRecovering
        let since = [micRecoveringSince, systemRecoveringSince].compactMap { $0 }.min()
        let hint = ReconnectHint.hint(recovering: recovering, recoveringSince: since,
                                      now: clock.uptime,
                                      availability: sourceAvailability, phaseIsRecording: isRecording)
        if hint != sourceHint { sourceHint = hint }
    }

    /// One health tick (the 0.5 s timer calls it; tests call it directly after advancing their clock).
    func checkSourceHealth() {
        guard isRecording else { return }

        updateReconnecting()
        driveLateAttach()
        evaluateAllLost()

        let stale = SourceLossPolicy.staleSources(
            now: clock.now,
            lastMic: lastMicBufferAt.withLock { $0 },
            lastSystem: lastSystemBufferAt.withLock { $0 },
            monitorSystem: true,
            micRecovering: micRecovering,
            systemRecovering: systemRecovering,
            timeout: sourceDropoutTimeout
        )

        // A stale mic first gets a re-attach; if that gives up the source becomes absent (late attach).
        if stale.contains(.microphone) {
            micCapture?.sourceStale()
        }

        // A stale system stream also gets a re-attach first; if that gives up the source becomes absent.
        if stale.contains(.systemAudio) {
            systemCapture?.sourceStale()
        }
    }

    /// Seconds since the recording started at `date`.
    private func elapsed(at date: Date) -> TimeInterval {
        max(0, date.timeIntervalSince(startTime ?? date))
    }

    /// Both sources stayed absent for the grace period: report it once. The owner stops the recording.
    private func evaluateAllLost() {
        guard isRecording, reportedLoss.isEmpty else { return }
        // Only sources that were attached at some point were "lost" (a system-only session never had a microphone).
        guard let loss = AllLostReport.make(availability: sourceAvailability, everAttached: everAttached,
                                            nowElapsed: elapsed(at: clock.now)) else { return }
        reportedLoss = Dictionary(uniqueKeysWithValues: loss.sources.map { ($0, loss.atElapsed) })
        print("⚠️ No audio source left since \(String(format: "%.1f", loss.atElapsed))s")
        onCaptureIssue?(.sourcesLost(loss))
    }

    private func reportWriteError(_ error: Error) {
        guard isRecording, !didReportWriteError else { return }
        didReportWriteError = true
        print("⚠️ Audio write error: \(error.localizedDescription)")
        onCaptureIssue?(.writeError(error.localizedDescription))
    }

    /// Sources this recording has captured at some point (the ones the all-lost report names).
    /// Empty when no session is active.
    var capturedSources: Set<CaptureSource> {
        guard micCapture != nil || systemCapture != nil else { return [] }
        return everAttached.isEmpty ? [.microphone, .systemAudio] : everAttached
    }
}
