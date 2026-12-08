import Foundation
import AVFoundation
import Combine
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
    private var micCapture: MicrophoneCapture?
    
    /// System audio capture
    private var systemCapture: SystemAudioCapture?
    
    /// Microphone file writer
    private var micWriter: AudioFileWriter?
    
    /// System audio file writer
    private var systemWriter: AudioFileWriter?
    
    /// Current recording folder URL
    private var recordingFolderURL: URL?
    
    /// Timer for tracking duration
    private var durationTimer: Timer?
    
    /// Recording start time
    private var startTime: Date?

    /// Callback for a lost source (re-attach gave up, stream stale, format rejected) or a write error.
    /// Every report is fatal for the recording: the owner decides and stops it.
    var onCaptureIssue: ((CaptureIssue) -> Void)?

    private var sourceHealthTimer: Timer?
    /// Written from the audio / ScreenCaptureKit queues on every buffer, read on the main actor by the health timer:
    /// lock-protected so the two never race (a lock plus a plain `Date` store: no allocation per buffer).
    private let lastMicBufferAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private let lastSystemBufferAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private var monitorSystemSource = false
    /// Which sources are attached in this session. In this version nothing changes it after the start (losses are fatal).
    private var sourceAvailability = SourceAvailability(microphone: .attached, systemAudio: .attached)
    /// Sources already reported as lost, with the moment (seconds since start) each went away. Reset per recording.
    private var lostSources: [CaptureSource: TimeInterval] = [:]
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
        lostSources = [:]
        didReportWriteError = false
        sourceAvailability = SourceAvailability(microphone: .attached, systemAudio: .attached)

        // Step 1: Create recording folder
        let folderURL = try createRecordingFolder()
        recordingFolderURL = folderURL
        
        // Step 2: Create microphone capture and start to get format.
        // No input device is not fatal by itself: the recording may run on system audio only.
        let mic = MicrophoneCapture()
        var micResult = SourceStartResult.started
        var micError: Error?
        do {
            try mic.start()
        } catch AudioCaptureError.noMicrophoneFound {
            micResult = .absent
        } catch {
            micResult = .failed
            micError = error
        }
        if StartPlan.decide(mic: micResult, system: .failed) == .failMic, let micError {
            micCapture = mic
            throw micError
        }

        var micFormat: AVAudioFormat?
        if micResult == .started {
            micCapture = mic
            guard let format = mic.recordingFormat else {
                throw AudioCaptureError.invalidAudioFormat
            }
            micFormat = format
        } else {
            // Not capturing: no mic capture object, no mic.caf, no health monitoring
            mic.stop()
            print("⚠️ No microphone found")
        }
        
        // Step 3: Try to create system audio capture (optional while a microphone is attached)
        let system = SystemAudioCapture()
        systemCapture = system
        
        var systemFormat: AVAudioFormat?
        var systemResult = SourceStartResult.started
        do {
            try await system.start()
            systemFormat = system.recordingFormat
        } catch {
            print("⚠️ System audio capture failed: \(error.localizedDescription)")
            print("📝 Recording microphone only. Grant Screen Recording permission in System Settings for system audio.")
            systemResult = .failed
            system.stop()
            systemCapture = nil
        }
        try Task.checkCancellation()

        // A system stream without a usable format cannot be the only source
        if micResult == .absent, systemResult == .started, systemFormat == nil {
            systemResult = .failed
        }
        switch StartPlan.decide(mic: micResult, system: systemResult) {
        case .proceed: break
        case .failNoSources: throw AudioCaptureError.noAudioSources
        case .failMic: throw micError ?? AudioCaptureError.invalidAudioFormat
        }
        sourceAvailability = SourceAvailability(
            microphone: micResult == .started ? .attached : .absent(since: 0, retry: true),
            systemAudio: systemResult == .started ? .attached : .absent(since: 0, retry: true))
        
        // Step 4: Create file writers (only for attached sources)
        var micWriter: AudioFileWriter?
        if let micFormat {
            let micFileURL = folderURL.appendingPathComponent("mic.caf")
            let writer = try AudioFileWriter(
                url: micFileURL,
                sampleRate: micFormat.sampleRate,
                channels: micFormat.channelCount
            )
            writer.onWriteError = { [weak self] error in
                Task { @MainActor in
                    self?.reportWriteError(error)
                }
            }
            // A format we cannot write is a lost microphone (fatal), not a storage problem.
            writer.onFormatRejected = { [weak self] spec in
                Task { @MainActor in
                    print("❌ Mic format rejected (\(spec.sampleRate)Hz, \(spec.channels)ch)")
                    self?.reportLoss(.microphone, at: Date())
                }
            }
            self.micWriter = writer
            try writer.start()
            micWriter = writer
        }

        // Only create system writer if system audio is available
        if let systemFormat = systemFormat {
            let systemFileURL = folderURL.appendingPathComponent("system.caf")
            let systemWriter = try AudioFileWriter(
                url: systemFileURL,
                sampleRate: systemFormat.sampleRate,
                channels: systemFormat.channelCount
            )
            systemWriter.onWriteError = { [weak self] error in
                Task { @MainActor in
                    self?.reportWriteError(error)
                }
            }
            self.systemWriter = systemWriter
            try systemWriter.start()
        }
        
        // Step 6: Setup audio callbacks
        if micResult == .started {
            let micClock = lastMicBufferAt
            mic.onAudioBuffer = { [weak self, weak micWriter] buffer, time in
                micClock.withLock { $0 = Date() }
                micWriter?.write(buffer, at: time)

                Task { @MainActor in
                    self?.inputLevel = mic.inputLevel
                }
            }

            mic.onConfigurationChanged = { [weak self] in
                self?.lastMicBufferAt.withLock { $0 = Date() }
                self?.micLostAt = nil
            }

            // Re-attach gave up: the existing stop path takes over.
            mic.onEngineFailed = { [weak self] in
                guard let self else { return }
                let lostAt = self.micLostAt ?? Date()
                self.setMicRecovering(false)
                self.reportLoss(.microphone, at: lostAt)
                self.micLostAt = nil
            }

            mic.onRecoveryChanged = { [weak self] recovering in
                self?.setMicRecovering(recovering)
            }
        
        }
        
        // Setup system audio callback only if available
        if let system = systemCapture {
            let systemClock = lastSystemBufferAt
            system.onAudioBuffer = { [weak systemWriter] buffer, time in
                systemClock.withLock { $0 = Date() }
                systemWriter?.write(buffer, at: time)
            }

            // Re-attach gave up: the existing stop path takes over.
            system.onStreamFailed = { [weak self] _ in
                guard let self else { return }
                let lostAt = self.systemLostAt ?? self.lastSystemBufferAt.withLock { $0 } ?? Date()
                self.setSystemRecovering(false)
                self.reportLoss(.systemAudio, at: lostAt)
                self.systemLostAt = nil
            }

            system.onRecoveryChanged = { [weak self] recovering in
                self?.setSystemRecovering(recovering)
            }
        }

        configureSourceHealthMonitoring(micAvailable: micCapture != nil, systemAvailable: systemCapture != nil)
        
        // Step 7: Start duration timer
        startDurationTimer()
        
        isRecording = true
        updateReconnecting()
    }
    
    /// Release everything a failed or cancelled start attempt created.
    /// Deletes the attempt's folder when it holds no usable audio.
    private func abortStart() {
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
        recordingFolderURL = nil
    }

    /// Stop recording, mix audio files, and report which file to save
    func stopRecording() async -> RecordingStopResult {
        guard isRecording else { return .failed }
        
        // Stop duration timer
        durationTimer?.invalidate()
        durationTimer = nil
        sourceHealthTimer?.invalidate()
        sourceHealthTimer = nil
        
        // Stop captures (this also cancels any pending re-attach)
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

        lostSources = [:]
        didReportWriteError = false
        
        switch StopTrackPlan.plan(mic: micInfo, system: systemInfo) {
        case .none:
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
    
    // MARK: - Private Methods
    
    /// Create recording folder with timestamp
    private func createRecordingFolder() throws -> URL {
        let recordingsRootURL = try AppSettings.ensureRecordingsRootExists()
        
        // Generate folder name with timestamp
        let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let folderName = "recording_\(timestamp)"
        let folderURL = recordingsRootURL.appendingPathComponent(folderName)
        
        // Create recording folder
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        
        return folderURL
    }
    
    /// Start timer for tracking duration
    private func startDurationTimer() {
        let recordingStart = Date()
        startTime = recordingStart
        duration = 0
        
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in
                self.duration = Date().timeIntervalSince(recordingStart)
            }
        }
    }

    private func configureSourceHealthMonitoring(micAvailable: Bool, systemAvailable: Bool) {
        monitorSystemSource = systemAvailable

        let now = Date()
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
        micRecoveringSince = recovering ? ProcessInfo.processInfo.systemUptime : nil
        if recovering {
            micLostAt = lastMicBufferAt.withLock { $0 } ?? Date()
        } else {
            // micLostAt stays: `onEngineFailed` follows the "not recovering" report and reads it
            lastMicBufferAt.withLock { $0 = Date() }
        }
        updateReconnecting()
    }

    private func setSystemRecovering(_ recovering: Bool) {
        guard recovering != systemRecovering else { return }
        systemRecovering = recovering
        systemRecoveringSince = recovering ? ProcessInfo.processInfo.systemUptime : nil
        if recovering {
            systemLostAt = lastSystemBufferAt.withLock { $0 } ?? Date()
        } else {
            systemLostAt = nil
            lastSystemBufferAt.withLock { $0 = Date() }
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
                                      now: ProcessInfo.processInfo.systemUptime,
                                      availability: sourceAvailability, phaseIsRecording: isRecording)
        if hint != sourceHint { sourceHint = hint }
    }

    private func checkSourceHealth() {
        guard isRecording else { return }

        updateReconnecting()

        let stale = SourceLossPolicy.staleSources(
            now: Date(),
            lastMic: lastMicBufferAt.withLock { $0 },
            lastSystem: lastSystemBufferAt.withLock { $0 },
            monitorSystem: monitorSystemSource,
            micRecovering: micRecovering,
            systemRecovering: systemRecovering,
            timeout: sourceDropoutTimeout
        )

        // A stale mic first gets a re-attach; it stops the recording only if that gives up.
        if stale.contains(.microphone) {
            micCapture?.sourceStale()
        }

        // A stale system stream also gets a re-attach first; it is a loss only if that gives up.
        if stale.contains(.systemAudio) {
            systemCapture?.sourceStale()
        }
    }

    /// Seconds since the recording started at `date`.
    private func elapsed(at date: Date) -> TimeInterval {
        max(0, date.timeIntervalSince(startTime ?? date))
    }

    /// A source is gone for good. Reported once per source; the owner stops the recording.
    private func reportLoss(_ source: CaptureSource, at date: Date) {
        guard isRecording, lostSources[source] == nil else { return }
        let atElapsed = elapsed(at: date)
        lostSources[source] = atElapsed
        print("⚠️ Audio source lost: \(source) at \(String(format: "%.1f", atElapsed))s")
        onCaptureIssue?(.sourcesLost(SourceLoss(sources: [source], atElapsed: atElapsed)))
    }

    private func reportWriteError(_ error: Error) {
        guard isRecording, !didReportWriteError else { return }
        didReportWriteError = true
        print("⚠️ Audio write error: \(error.localizedDescription)")
        onCaptureIssue?(.writeError(error.localizedDescription))
    }

    /// Sources this recording captures: only the ones that were attached at start.
    var capturedSources: Set<CaptureSource> {
        var sources: Set<CaptureSource> = []
        if micCapture != nil { sources.insert(.microphone) }
        if systemCapture != nil { sources.insert(.systemAudio) }
        return sources
    }
}
