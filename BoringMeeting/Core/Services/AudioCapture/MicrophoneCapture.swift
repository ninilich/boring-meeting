import Foundation
import AVFoundation
import Combine
import CoreAudio

typealias AudioBufferHandler = (AVAudioPCMBuffer, AVAudioTime) -> Void

/// Storage for an audio callback that is read on an audio / ScreenCaptureKit queue while the main actor replaces it.
/// The getter copies the closure out under the lock; the caller invokes it outside the lock.
final class AudioBufferHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AudioBufferHandler?

    var handler: AudioBufferHandler? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}

/// Captures audio from microphone using AVAudioEngine
@MainActor
class MicrophoneCapture: ObservableObject {

    // MARK: - Published Properties

    @Published var isCapturing = false
    @Published var inputLevel: Float = 0.0

    // MARK: - Private Properties

    private var audioEngine: AVAudioEngine?
    private var inputNode: AVAudioInputNode?
    private var engineConfigObserver: NSObjectProtocol?
    private var coalescer = MicRestartCoalescer()
    /// Deadline timer or verification timer of the current recovery step (never both at once).
    private var timerTask: Task<Void, Never>?
    /// Bumped on every new timer and on stop; a fired timer of an older generation does nothing.
    private var generation = 0
    /// Identifies the engine whose tap is installed; buffers from older taps are ignored.
    private var engineToken = 0
    private var awaitingFirstBuffer = false
    private var lastReportedRecovering = false
    private var zeroWatch = ZeroWatch()
    /// Extra trigger next to the engine notification: the system default input device changed.
    private let inputListener: DefaultInputListener

    /// Callback for captured audio buffers. Read on the tap thread, replaced on the main actor: lock-protected.
    var onAudioBuffer: AudioBufferHandler? {
        get { bufferHandler.handler }
        set { bufferHandler.handler = newValue }
    }
    private let bufferHandler = AudioBufferHandlerBox()

    /// Hardware input format (read before the tap is installed). The writer converts to its fixed file format.
    private(set) var recordingFormat: AVAudioFormat?

    /// Called when engine restarts successfully after a configuration change
    var onConfigurationChanged: (() -> Void)?

    /// Called when the microphone could not be re-attached in time (the only failure path)
    var onEngineFailed: (() -> Void)?

    /// Called with true when a re-attach starts (waiting or restarting) and false when it ends
    var onRecoveryChanged: ((Bool) -> Void)?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - Initialization

    /// `inputListener` is owned by this capture (it sets its callback); do not share one with another owner.
    init(inputListener: DefaultInputListener? = nil) {
        self.inputListener = inputListener ?? DefaultInputListener()
    }

    deinit {
        // The listener removes its own block in its deinit.
        inputNode?.removeTap(onBus: 0)
        audioEngine?.stop()
    }

    // MARK: - Public Methods

    /// Start capturing audio from microphone
    func start() throws {
        guard !isCapturing else {
            throw AudioCaptureError.alreadyRecording
        }

        print("🎤 Starting microphone capture...")

        // Re-callable after a give-up or a failed start: drop everything a previous run may have left behind.
        cancelTimer()
        tearDownEngine()
        awaitingFirstBuffer = false
        inputListener.stop()

        coalescer = MicRestartCoalescer()
        lastReportedRecovering = false
        zeroWatch.reset()

        let engine = AVAudioEngine()
        audioEngine = engine

        let input = engine.inputNode
        inputNode = input

        // Re-read right before installing the tap; the route may still be settling
        let micFormat = input.inputFormat(forBus: 0)
        recordingFormat = micFormat

        guard micFormat.channelCount > 0, micFormat.sampleRate > 0 else {
            recordingFormat = nil
            audioEngine = nil
            inputNode = nil
            throw AudioCaptureError.noMicrophoneFound
        }

        print("🎤 Format: \(micFormat.sampleRate)Hz, \(micFormat.channelCount)ch")

        installTap(on: input)

        do {
            try engine.start()
            isCapturing = true
            print("✅ Microphone capture started")
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
            inputNode = nil
            recordingFormat = nil
            throw AudioCaptureError.audioEngineStartFailed(error.localizedDescription)
        }

        observeEngineConfigurationChanges(engine: engine)
        addDefaultInputListener()
    }

    /// Stop capturing audio
    func stop() {
        // Terminal for the re-attach: cancel pending timers so nothing restarts after this.
        coalescer.stop()
        cancelTimer()
        awaitingFirstBuffer = false
        removeDefaultInputListener()
        guard isCapturing else {
            notifyRecoveryIfChanged()
            return
        }

        stopObservingEngineConfigurationChanges()
        inputNode?.removeTap(onBus: 0)
        audioEngine?.stop()

        audioEngine = nil
        inputNode = nil
        recordingFormat = nil
        isCapturing = false
        inputLevel = 0.0
        notifyRecoveryIfChanged()

        print("✅ Microphone stopped")
    }

    /// The manager saw no buffers for too long without a change event: try one re-attach before the source counts as lost.
    func sourceStale() {
        guard isCapturing else { return }
        print("⚠️ Microphone delivers no audio — attempting re-attach")
        apply(coalescer.sourceStale(now: now))
    }

    // MARK: - Private Methods

    /// Installs the tap with `format: nil` so the engine uses the hardware format. A format that differs from the
    /// hardware raises an uncatchable NSException; buffers keep their real format and the writer converts them.
    private func installTap(on input: AVAudioInputNode) {
        let bufferSize: AVAudioFrameCount = 4096
        engineToken += 1
        let token = engineToken
        input.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [weak self] buffer, time in
            guard let self else { return }
            // The zero check runs here (no allocation, early exit); the main actor only gets the verdict.
            let allZero = Self.isAllZero(buffer)
            Task { @MainActor in
                self.bufferArrived(token: token)
                self.calculateInputLevel(buffer: buffer)
                self.watchForZeros(allZero: allZero, token: token)
            }
            // Copied out under the lock, called outside it
            self.bufferHandler.handler?(buffer, time)
        }
    }

    private func observeEngineConfigurationChanges(engine: AVAudioEngine) {
        stopObservingEngineConfigurationChanges()
        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleEngineConfigurationChange()
            }
        }
    }

    private func stopObservingEngineConfigurationChanges() {
        if let observer = engineConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            engineConfigObserver = nil
        }
    }

    private func addDefaultInputListener() {
        inputListener.onChange = { [weak self] in
            self?.handleDefaultInputChange()
        }
        inputListener.start()
    }

    private func removeDefaultInputListener() {
        inputListener.stop()
        inputListener.onChange = nil
    }

    /// Goes through the same coalescer as the engine notification, so bursts merge and restarts never overlap.
    private func handleDefaultInputChange() {
        guard isCapturing else { return }
        print("⚠️ Default input device changed — re-attach scheduled")
        apply(coalescer.configChanged(now: now))
    }

    /// Zeros alone never stop the recording; after 30 s of exact zeros ask for ONE re-attach per episode.
    /// `allZero` is computed on the tap thread; only the verdict reaches the main actor.
    private func watchForZeros(allZero: Bool, token: Int) {
        guard isCapturing, token == engineToken else { return }
        if zeroWatch.ingest(allZero: allZero, at: now) == .requestReattach {
            print("⚠️ Microphone delivered only digital zeros for \(Int(ZeroWatch.threshold)) s — attempting one re-attach")
            apply(coalescer.configChanged(now: now))
        }
    }

    private func handleEngineConfigurationChange() {
        guard isCapturing else { return }
        print("⚠️ AVAudioEngine configuration changed — re-attach scheduled")
        apply(coalescer.configChanged(now: now))
    }

    // MARK: - Re-attach

    private func apply(_ action: MicRestartCoalescer.Action) {
        switch action {
        case .none:
            break
        case .schedule(let at):
            scheduleDeadline(at: at)
        case .restartNow:
            restartEngine()
        case .giveUp:
            print("❌ Microphone could not be re-attached — giving up")
            cancelTimer()
            tearDownEngine()
            awaitingFirstBuffer = false
            recordingFormat = nil
            isCapturing = false
            inputLevel = 0.0
            removeDefaultInputListener()
            notifyRecoveryIfChanged()
            onEngineFailed?()
            return
        }
        notifyRecoveryIfChanged()
    }

    private func notifyRecoveryIfChanged() {
        let recovering = coalescer.isRecovering
        guard recovering != lastReportedRecovering else { return }
        lastReportedRecovering = recovering
        onRecoveryChanged?(recovering)
    }

    private func cancelTimer() {
        generation += 1
        timerTask?.cancel()
        timerTask = nil
    }

    /// One timer slot: a new schedule replaces the old one. A timer of an older generation does nothing.
    private func startTimer(after delay: TimeInterval, _ fire: @escaping @MainActor (MicrophoneCapture) -> Void) {
        cancelTimer()
        let token = generation
        timerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, delay)))
            guard !Task.isCancelled, let self, self.generation == token, self.isCapturing else { return }
            fire(self)
        }
    }

    private func scheduleDeadline(at deadline: TimeInterval) {
        startTimer(after: deadline - now) { mic in
            let action = mic.coalescer.deadlineReached(now: mic.now)
            // The sleep clock and `now` (system uptime) can differ across sleep: if the deadline is not due yet,
            // re-arm for the remaining time instead of leaving the state waiting forever.
            if action == .none, case .waiting(let until, _) = mic.coalescer.state {
                mic.scheduleDeadline(at: max(until, mic.now + 0.05))
                return
            }
            mic.apply(action)
        }
    }

    private func tearDownEngine() {
        stopObservingEngineConfigurationChanges()
        inputNode?.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        inputNode = nil
    }

    /// Builds a fresh engine on the current default input. Success is reported only when its first buffer arrives.
    private func restartEngine() {
        tearDownEngine()
        awaitingFirstBuffer = false

        // Re-read the format right before installing the tap; a zero format counts as a failed attempt.
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let newFormat = input.inputFormat(forBus: 0)

        guard newFormat.channelCount > 0, newFormat.sampleRate > 0 else {
            print("⚠️ Microphone restart attempt failed — no input channels")
            finishRestart(success: false)
            return
        }

        installTap(on: input)

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            print("⚠️ Microphone restart attempt failed: \(error.localizedDescription)")
            finishRestart(success: false)
            return
        }

        audioEngine = engine
        inputNode = input
        recordingFormat = newFormat
        observeEngineConfigurationChanges(engine: engine)
        awaitingFirstBuffer = true
        startTimer(after: MicRestartCoalescer.verifyTimeout) { mic in
            guard mic.awaitingFirstBuffer else { return }
            print("⚠️ Microphone restart attempt failed — no audio arrived in time")
            mic.finishRestart(success: false)
        }
    }

    private func bufferArrived(token: Int) {
        guard awaitingFirstBuffer, token == engineToken, isCapturing else { return }
        awaitingFirstBuffer = false
        cancelTimer()
        print("✅ Microphone engine restarted after configuration change")
        finishRestart(success: true)
    }

    private func finishRestart(success: Bool) {
        if !success {
            // Do not leave a started engine on a dead device running during the backoff.
            tearDownEngine()
            awaitingFirstBuffer = false
        }
        let action = coalescer.restartFinished(success: success, now: now)
        if success { onConfigurationChanged?() }
        apply(action)
    }

    /// True when every sample of every channel is exactly zero (no frames or no float data: false).
    nonisolated private static func isAllZero(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channels = buffer.floatChannelData else { return false }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return false }
        for channel in 0..<Int(buffer.format.channelCount) {
            if !ZeroWatch.isAllZero(UnsafeBufferPointer(start: channels[channel], count: frames)) { return false }
        }
        return true
    }

    private func calculateInputLevel(buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }

        let channelCount = Int(buffer.format.channelCount)
        let frameLength = Int(buffer.frameLength)

        var sum: Float = 0.0

        for channel in 0..<channelCount {
            let samples = channelData[channel]
            for frame in 0..<frameLength {
                sum += abs(samples[frame])
            }
        }

        let average = sum / Float(frameLength * channelCount)

        let smoothing: Float = 0.7
        inputLevel = (inputLevel * smoothing) + (average * (1.0 - smoothing))
    }
}
