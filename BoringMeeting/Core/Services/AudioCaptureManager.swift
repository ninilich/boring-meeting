import Foundation
import AVFoundation
import Combine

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

    /// True while a source is being re-attached for more than a moment (drives the "Reconnecting audio..." hint)
    @Published private(set) var isReconnecting = false
    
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

    /// Callback when any active audio source stops delivering buffers
    var onSourceDropoutDetected: ((String) -> Void)?

    private var sourceHealthTimer: Timer?
    private var lastMicBufferAt: Date?
    private var lastSystemBufferAt: Date?
    private var monitorSystemSource = false
    private var didReportSourceDropout = false
    private let sourceDropoutTimeout: TimeInterval = 4.0

    /// Microphone re-attach in progress (the stale check is skipped while true)
    private var micRecovering = false
    private var micRecoveringSince: TimeInterval?
    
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
        // Step 1: Create recording folder
        let folderURL = try createRecordingFolder()
        recordingFolderURL = folderURL
        
        // Step 2: Create microphone capture and start to get format
        let mic = MicrophoneCapture()
        micCapture = mic
        try mic.start()
        
        guard let micFormat = mic.recordingFormat else {
            throw AudioCaptureError.invalidAudioFormat
        }
        
        // Step 3: Try to create system audio capture (graceful degradation if fails)
        let system = SystemAudioCapture()
        systemCapture = system
        
        var systemFormat: AVAudioFormat?
        do {
            try await system.start()
            systemFormat = system.recordingFormat
        } catch {
            print("⚠️ System audio capture failed: \(error.localizedDescription)")
            print("📝 Recording microphone only. Grant Screen Recording permission in System Settings for system audio.")
            // Continue with mic only
            system.stop()
            systemCapture = nil
        }
        try Task.checkCancellation()
        
        // Step 4: Create file writers
        let micFileURL = folderURL.appendingPathComponent("mic.caf")
        
        let micWriter = try AudioFileWriter(
            url: micFileURL,
            sampleRate: micFormat.sampleRate,
            channels: micFormat.channelCount
        )
        micWriter.onWriteError = { [weak self] error in
            Task { @MainActor in
                self?.onSourceDropoutDetected?("write-error: \(error.localizedDescription)")
            }
        }
        // S3 will turn this into a forced stop; for now it is only logged and the recording continues.
        micWriter.onFormatRejected = { [weak self] spec in
            Task { @MainActor in
                let elapsed = self?.startTime.map { Date().timeIntervalSince($0) } ?? 0
                print("❌ Mic format rejected (\(spec.sampleRate)Hz, \(spec.channels)ch) at \(String(format: "%.1f", elapsed))s")
            }
        }
        self.micWriter = micWriter
        try micWriter.start()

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
                    self?.onSourceDropoutDetected?("write-error: \(error.localizedDescription)")
                }
            }
            self.systemWriter = systemWriter
            try systemWriter.start()
        }
        
        // Step 6: Setup audio callbacks
        mic.onAudioBuffer = { [weak self, weak micWriter] buffer, time in
            self?.lastMicBufferAt = Date()
            micWriter?.write(buffer)

            Task { @MainActor in
                self?.inputLevel = mic.inputLevel
            }
        }

        mic.onConfigurationChanged = { [weak self] in
            self?.lastMicBufferAt = Date()
        }

        // Re-attach gave up: the existing stop path takes over.
        mic.onEngineFailed = { [weak self] in
            self?.setMicRecovering(false)
            self?.onSourceDropoutDetected?("microphone")
        }

        mic.onRecoveryChanged = { [weak self] recovering in
            self?.setMicRecovering(recovering)
        }
        
        // Setup system audio callback only if available
        if let system = systemCapture {
            system.onAudioBuffer = { [weak self, weak systemWriter] buffer, time in
                self?.lastSystemBufferAt = Date()
                systemWriter?.write(buffer)
            }
        }

        configureSourceHealthMonitoring(systemAvailable: systemCapture != nil)
        
        // Step 7: Start duration timer
        startDurationTimer()
        
        isRecording = true
    }
    
    /// Release everything a failed or cancelled start attempt created.
    /// Deletes the attempt's folder when it holds no usable audio.
    private func abortStart() {
        micCapture?.onAudioBuffer = nil
        micCapture?.onConfigurationChanged = nil
        micCapture?.onEngineFailed = nil
        micCapture?.onRecoveryChanged = nil
        systemCapture?.onAudioBuffer = nil
        micCapture?.stop()
        resetRecoveryState()
        micCapture = nil
        systemCapture?.stop()
        systemCapture = nil
        micWriter?.finalize()
        micWriter = nil
        systemWriter?.finalize()
        systemWriter = nil
        durationTimer?.invalidate()
        durationTimer = nil
        sourceHealthTimer?.invalidate()
        sourceHealthTimer = nil
        isRecording = false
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
        
        systemCapture?.stop()
        systemCapture = nil
        
        // Finalize files
        micWriter?.finalize()
        micWriter = nil
        
        systemWriter?.finalize()
        systemWriter = nil
        
        isRecording = false
        inputLevel = 0.0
        
        guard let folderURL = recordingFolderURL else {
            return .failed
        }

        didReportSourceDropout = false
        
        let micURL = folderURL.appendingPathComponent("mic.caf")
        let systemURL = folderURL.appendingPathComponent("system.caf")
        let fm = FileManager.default
        let micBytes = ((try? fm.attributesOfItem(atPath: micURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let systemExists = fm.fileExists(atPath: systemURL.path)
        
        if systemExists {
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
            switch StopFallback.decide(systemExists: true, mixSucceeded: mixSucceeded, micBytes: micBytes) {
            case .useNormalFile: return .saved(mixedURL)
            case .useMicOnly: return .savedMicOnlyAfterMixFailure(micURL)
            case .fail: return .failed
            }
        } else {
            // Only microphone recorded - return mic.caf
            print("📝 Using microphone recording only (no system audio)")
            recordingFolderURL = nil
            // Kept as before: even a very short mic-only recording is saved; only a missing file fails.
            return fm.fileExists(atPath: micURL.path) ? .saved(micURL) : .failed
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

    private func configureSourceHealthMonitoring(systemAvailable: Bool) {
        didReportSourceDropout = false
        monitorSystemSource = systemAvailable

        let now = Date()
        lastMicBufferAt = now
        lastSystemBufferAt = systemAvailable ? now : nil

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
        if !recovering { lastMicBufferAt = Date() }
        updateReconnecting()
    }

    private func resetRecoveryState() {
        micRecovering = false
        micRecoveringSince = nil
        updateReconnecting()
    }

    private func updateReconnecting() {
        let show = ReconnectHint.isVisible(recovering: micRecovering, since: micRecoveringSince,
                                           now: ProcessInfo.processInfo.systemUptime,
                                           phaseIsRecording: isRecording)
        if show != isReconnecting { isReconnecting = show }
    }

    private func checkSourceHealth() {
        guard isRecording, !didReportSourceDropout else { return }

        updateReconnecting()

        let stale = SourceLossPolicy.staleSources(
            now: Date(),
            lastMic: lastMicBufferAt,
            lastSystem: lastSystemBufferAt,
            monitorSystem: monitorSystemSource,
            micRecovering: micRecovering,
            systemRecovering: false,
            timeout: sourceDropoutTimeout
        )

        // A stale mic first gets a re-attach; it stops the recording only if that gives up.
        if stale.contains(.microphone) {
            micCapture?.sourceStale()
        }

        if stale.contains(.systemAudio) {
            reportSourceDropout(reason: "system-audio")
        }
    }

    private func reportSourceDropout(reason: String) {
        guard !didReportSourceDropout else { return }
        didReportSourceDropout = true
        sourceHealthTimer?.invalidate()
        sourceHealthTimer = nil
        print("⚠️ Audio source dropout detected: \(reason)")
        onSourceDropoutDetected?(reason)
    }
}
