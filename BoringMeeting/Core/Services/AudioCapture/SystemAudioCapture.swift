import Foundation
import ScreenCaptureKit
import AVFoundation
import Combine

/// Captures system audio using ScreenCaptureKit
@MainActor
class SystemAudioCapture: NSObject, ObservableObject {

    /// `AVAudioTime` carrying the presentation time as host time; no host time when it is missing or unusable.
    static func audioTime(presentationSeconds: TimeInterval?) -> AVAudioTime {
        if let seconds = presentationSeconds, seconds.isFinite, seconds >= 0 {
            return AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds))
        }
        return AVAudioTime(sampleTime: 0, atRate: 48000)
    }
    
    // MARK: - Published Properties
    
    @Published var isCapturing = false
    
    // MARK: - Private Properties
    
    private var stream: SCStream?
    private var streamOutput: SystemAudioStreamOutput?
    /// Receives `didStopWithError`; kept alive here because SCStream does not own its delegate.
    private let streamDelegate = SystemAudioStreamDelegate()

    private var policy = SystemRestartPolicy()
    /// Deadline timer or verification timer of the current recovery step (never both at once).
    private var timerTask: Task<Void, Never>?
    /// Bumped on every new timer and on stop; a fired timer of an older generation does nothing.
    private var timerGeneration = 0
    /// Identifies the running re-attach attempt; bumped on every attempt and on stop so late completions are ignored.
    private var attemptID = 0
    private var awaitingFirstBuffer = false
    /// Attempt whose first buffer already arrived (it can beat the continuation of `startCapture`).
    private var firstBufferSeenAttempt: Int?
    private var lastReportedRecovering = false
    /// Longest time `startCapture` may take before the attempt counts as failed.
    private static let startTimeout: TimeInterval = 10.0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Called with true when a re-attach starts (waiting or starting) and false when it ends
    var onRecoveryChanged: ((Bool) -> Void)?

    /// Called when the stream could not be re-attached (the only failure path after a successful start).
    /// `permanent` is true when the last SCStream error says the user or the system ended capture on purpose
    /// (`!SystemRestartPolicy.isRestartable(code:)`): the owner must not re-grab the screen.
    var onStreamFailed: ((_ permanent: Bool) -> Void)?
    /// Last SCStream error code seen (stream stop or failed start); nil when none or not an SCStream error.
    private var lastStreamErrorCode: Int?
    /// True while `start()` is in flight (a second call throws instead of building a second stream).
    private var isStarting = false

    /// Callback for captured audio buffers (same interface as MicrophoneCapture). Read on the sample queue,
    /// replaced on the main actor: lock-protected.
    var onAudioBuffer: AudioBufferHandler? {
        get { bufferHandler.handler }
        set { bufferHandler.handler = newValue }
    }
    private let bufferHandler = AudioBufferHandlerBox()
    
    /// System audio format (usually 48kHz stereo)
    private(set) var audioFormat: AVAudioFormat?
    
    /// Recording format - 48kHz stereo Float32
    private(set) var recordingFormat: AVAudioFormat?
    
    // MARK: - Initialization
    
    override init() {
        super.init()
        streamDelegate.onStop = { [weak self] stoppedStream, error in
            Task { @MainActor in
                self?.handleStreamStopped(stoppedStream, error: error)
            }
        }
    }
    
    deinit {
        // Synchronous cleanup only - can't use async in deinit
        stream?.stopCapture()
        stream = nil
        streamOutput = nil
    }
    
    // MARK: - Public Methods
    
    /// Start capturing system audio
    /// System will automatically show Screen Recording permission dialog if needed
    /// Safe to call again after `stop()`, a give-up or a failed start: it always builds a fresh stream.
    /// A `stop()` while it is in flight cancels it (the stream it just started is stopped, `CancellationError`).
    func start() async throws {
        guard !isCapturing, !isStarting else {
            throw AudioCaptureError.alreadyRecording
        }
        isStarting = true
        defer { isStarting = false }
        
        print("🔊 Starting system audio capture...")

        // Forget everything a previous run may have left behind; late completions of it see an older id.
        cancelTimer()
        teardownStream()
        awaitingFirstBuffer = false
        attemptID += 1
        let id = attemptID
        lastStreamErrorCode = nil
        policy = SystemRestartPolicy()
        lastReportedRecovering = false
        
        // Get main display
        let display = try await firstDisplay()
        guard attemptID == id else { throw CancellationError() }
        
        let (newStream, output) = try makeStream(display: display, onFirstBuffer: nil)

        // Store references
        self.stream = newStream
        self.streamOutput = output
        
        // Start streaming
        do {
            try await newStream.startCapture()
        } catch {
            if stream === newStream { teardownStream() }
            throw error
        }
        guard attemptID == id else {
            // stop() ran while starting: do not leave this stream running.
            try? await newStream.stopCapture()
            if stream === newStream {
                streamOutput?.onAudioBuffer = nil
                stream = nil
                streamOutput = nil
            }
            throw CancellationError()
        }
        
        isCapturing = true
        
        // System audio is typically 48kHz stereo
        if let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000,
            channels: 2,
            interleaved: false
        ) {
            self.audioFormat = format
            self.recordingFormat = format
        }
        
        print("✅ System audio capture started")
    }
    
    /// Stop capturing system audio. Terminal for the re-attach: pending timers are cancelled and a start in flight
    /// is stopped when it finishes, so no second stream is left running.
    func stop() {
        policy.stop()
        cancelTimer()
        attemptID += 1
        awaitingFirstBuffer = false
        guard isCapturing else {
            notifyRecoveryIfChanged()
            return
        }
        
        // Stop stream synchronously (safe to call from deinit)
        stream?.stopCapture()
        
        // Clean up
        stream = nil
        streamOutput = nil
        audioFormat = nil
        isCapturing = false
        notifyRecoveryIfChanged()
        
        print("✅ System audio stopped")
    }

    /// The manager saw no buffers for too long: try a re-attach before the source counts as lost.
    func sourceStale() {
        guard isCapturing else { return }
        print("⚠️ System audio delivers no buffers — attempting re-attach")
        apply(policy.sourceStale(now: now))
    }

    // MARK: - Stream creation

    /// Builds the stream (delegate set, audio output added) without starting it.
    private func makeStream(display: SCDisplay, onFirstBuffer: (() -> Void)?) throws -> (SCStream, SystemAudioStreamOutput) {
        // Configure to capture system audio only (no display)
        let config = SCStreamConfiguration()
        
        // Audio settings
        config.capturesAudio = true
        config.sampleRate = 48000  // Standard system audio rate
        config.channelCount = 2    // Stereo
        
        // Keep valid display dimensions to avoid SCStream start failures
        config.width = display.width
        config.height = display.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 6

        print("🔊 Stream config: \(config.sampleRate)Hz, \(config.channelCount)ch, \(config.width)x\(config.height)")
        print("🖥️ Capture display ID: \(display.displayID)")
        
        // Create filter - capture display for audio
        let filter = SCContentFilter(
            display: display,
            excludingWindows: []
        )
        
        // Create stream; the delegate reports a stop we did not ask for
        let newStream = SCStream(
            filter: filter,
            configuration: config,
            delegate: streamDelegate
        )
        
        // Create output handler
        let output = SystemAudioStreamOutput()
        output.onFirstBuffer = onFirstBuffer
        let box = bufferHandler
        output.onAudioBuffer = { buffer, time in
            box.handler?(buffer, time)
        }
        
        // Add audio output
        try newStream.addStreamOutput(
            output,
            type: SCStreamOutputType.audio,
            sampleHandlerQueue: DispatchQueue(
                label: "org.ninil.boringmeeting.systemaudio",
                qos: .userInitiated
            )
        )
        return (newStream, output)
    }

    private func firstDisplay() async throws -> SCDisplay {
        let content: SCShareableContent
        if #available(macOS 14.0, *) {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
        } else {
            content = try await SCShareableContent.current
        }
        guard let display = content.displays.first else {
            throw AudioCaptureError.noDisplayFound
        }
        return display
    }

    // MARK: - Re-attach

    /// `didStopWithError` of the current stream. A stream we already replaced or stopped is ignored.
    private func handleStreamStopped(_ stoppedStream: SCStream, error: Error) {
        guard isCapturing, let current = stream, current === stoppedStream else { return }
        let nsError = error as NSError
        let code: Int? = nsError.domain == SCStreamErrorDomain ? nsError.code : nil
        lastStreamErrorCode = code
        print("⚠️ System audio stream stopped: \(nsError.domain) \(nsError.code)")
        // The stream of a running attempt died before it was verified: that attempt failed (backoff or give up).
        if case .starting = policy.state {
            if SystemRestartPolicy.isRestartable(code: code) {
                cancelTimer()
                finishAttempt(success: false)
                return
            }
        }
        // The stream is dead: drop it. The output must not feed the writer any more.
        stream = nil
        streamOutput?.onAudioBuffer = nil
        streamOutput = nil
        awaitingFirstBuffer = false
        apply(policy.streamStopped(code: code, now: now))
    }

    private func apply(_ action: SystemRestartPolicy.Action) {
        switch action {
        case .none, .stopStartedStream:
            break
        case .schedule(let at):
            scheduleDeadline(at: at)
        case .startNow:
            beginAttempt()
        case .giveUp:
            print("❌ System audio could not be re-attached — giving up")
            cancelTimer()
            attemptID += 1
            awaitingFirstBuffer = false
            teardownStream()
            audioFormat = nil
            isCapturing = false
            // The owner reads the moment the source went away while the recovery flag is still set.
            onStreamFailed?(!SystemRestartPolicy.isRestartable(code: lastStreamErrorCode))
            notifyRecoveryIfChanged()
            return
        }
        notifyRecoveryIfChanged()
    }

    private func notifyRecoveryIfChanged() {
        let recovering = policy.isRecovering
        guard recovering != lastReportedRecovering else { return }
        lastReportedRecovering = recovering
        onRecoveryChanged?(recovering)
    }

    private func cancelTimer() {
        timerGeneration += 1
        timerTask?.cancel()
        timerTask = nil
    }

    /// One timer slot: a new schedule replaces the old one. A timer of an older generation does nothing.
    private func startTimer(after delay: TimeInterval, _ fire: @escaping @MainActor (SystemAudioCapture) -> Void) {
        cancelTimer()
        let token = timerGeneration
        timerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, delay)))
            guard !Task.isCancelled, let self, self.timerGeneration == token, self.isCapturing else { return }
            fire(self)
        }
    }

    private func scheduleDeadline(at deadline: TimeInterval) {
        startTimer(after: deadline - now) { capture in
            let action = capture.policy.deadlineReached(now: capture.now)
            // The sleep clock and `now` (system uptime) can differ across sleep: re-arm if the deadline is not due yet.
            if action == .none, case .waiting(let until, _) = capture.policy.state {
                capture.scheduleDeadline(at: max(until, capture.now + 0.05))
                return
            }
            capture.apply(action)
        }
    }

    /// Stops and forgets the current stream (if any).
    private func teardownStream() {
        streamOutput?.onAudioBuffer = nil
        streamOutput?.onFirstBuffer = nil
        stream?.stopCapture()
        stream = nil
        streamOutput = nil
    }

    /// One attempt: a fresh stream, never overlapping another start. Success only when its first buffer arrives.
    private func beginAttempt() {
        teardownStream()
        awaitingFirstBuffer = false
        attemptID += 1
        let id = attemptID
        firstBufferSeenAttempt = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            var started: SCStream?
            do {
                let display = try await self.firstDisplay()
                guard self.attemptID == id else { return }
                let (newStream, output) = try self.makeStream(display: display) { [weak self] in
                    Task { @MainActor in self?.firstBufferArrived(attempt: id) }
                }
                self.stream = newStream
                self.streamOutput = output
                started = newStream
                // A start that hangs counts as a failed attempt; the late stream is stopped through attemptID.
                self.startTimer(after: Self.startTimeout) { capture in
                    guard capture.attemptID == id else { return }
                    print("⚠️ System audio restart attempt failed — start timed out")
                    capture.finishAttempt(success: false)
                }
                try await newStream.startCapture()
                guard self.attemptID == id else {
                    // Stopped or replaced while starting: do not leave this stream running.
                    try? await newStream.stopCapture()
                    _ = self.policy.startFinished(success: true, now: self.now)
                    return
                }
                self.cancelTimer()
                if self.firstBufferSeenAttempt == id {
                    print("✅ System audio stream restarted")
                    self.finishAttempt(success: true)
                    return
                }
                self.awaitingFirstBuffer = true
                self.startTimer(after: SystemRestartPolicy.verifyTimeout) { capture in
                    guard capture.awaitingFirstBuffer, capture.attemptID == id else { return }
                    print("⚠️ System audio restart attempt failed — no audio arrived in time")
                    capture.finishAttempt(success: false)
                }
            } catch {
                try? await started?.stopCapture()
                guard self.attemptID == id else {
                    _ = self.policy.startFinished(success: false, now: self.now)
                    return
                }
                let nsError = error as NSError
                if nsError.domain == SCStreamErrorDomain { self.lastStreamErrorCode = nsError.code }
                print("⚠️ System audio restart attempt failed: \(error.localizedDescription)")
                self.finishAttempt(success: false)
            }
        }
    }

    private func firstBufferArrived(attempt: Int) {
        guard attempt == attemptID, isCapturing else { return }
        firstBufferSeenAttempt = attempt
        guard awaitingFirstBuffer else { return }
        awaitingFirstBuffer = false
        cancelTimer()
        print("✅ System audio stream restarted")
        finishAttempt(success: true)
    }

    private func finishAttempt(success: Bool) {
        if !success {
            // Do not leave a started stream running during the backoff.
            attemptID += 1
            awaitingFirstBuffer = false
            teardownStream()
            // The user or the system ended capture on purpose (declined, stopped sharing): no further attempts
            if !SystemRestartPolicy.isRestartable(code: lastStreamErrorCode) {
                apply(policy.streamStopped(code: lastStreamErrorCode, now: now))
                return
            }
        }
        apply(policy.startFinished(success: success, now: now))
    }
}

// MARK: - Stream Output Handler

private class SystemAudioStreamOutput: NSObject, SCStreamOutput {
    
    /// Set on the main actor, read on the sample queue: lock-protected.
    var onAudioBuffer: AudioBufferHandler? {
        get { bufferHandler.handler }
        set { bufferHandler.handler = newValue }
    }
    private let bufferHandler = AudioBufferHandlerBox()
    /// One-shot, fired for the first delivered buffer (a single hop to the main actor, nothing per buffer).
    var onFirstBuffer: (() -> Void)?
    /// Only touched on the serial sample queue.
    private var firstBufferDone = false
    /// Per stream (one output object per stream). Only touched on the serial sample queue.
    private var clockChecked = false
    private var clockUsable = false
    private var convertedBufferCount: Int = 0
    private var conversionWarningCount: Int = 0
    
    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        
        // Convert CMSampleBuffer to AVAudioPCMBuffer
        guard let pcmBuffer = convertToAudioBuffer(sampleBuffer) else {
            return
        }
        
        // Extract timing information. The presentation timestamp is on the host clock (like the mic tap time),
        // so the writer can fill gaps; an invalid one yields a time without host time (plain append).
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var presentationSeconds: TimeInterval? = presentationTime.isValid ? presentationTime.seconds : nil
        if !clockChecked {
            // Once per stream: is the timestamp on the host clock? If not, append plainly for this stream.
            clockChecked = true
            let host = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            let pts = presentationSeconds ?? .nan
            clockUsable = GapFiller.isUsable(presentation: pts, host: host)
            if !clockUsable { print("System audio timestamps are not on the host clock, appending without gap filling") }
        }
        if !clockUsable { presentationSeconds = nil }
        let audioTime = SystemAudioCapture.audioTime(presentationSeconds: presentationSeconds)

        bufferHandler.handler?(pcmBuffer, audioTime)

        if !firstBufferDone {
            firstBufferDone = true
            onFirstBuffer?()
        }
    }
    
    /// Convert CMSampleBuffer to AVAudioPCMBuffer
    private func convertToAudioBuffer(_ sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return nil
        }
        
        let audioStreamBasicDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
        guard let asbd = audioStreamBasicDescription else {
            return nil
        }
        
        // Source format as delivered by ScreenCaptureKit
        guard let sourceFormat = AVAudioFormat(streamDescription: asbd) else {
            return nil
        }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else {
            return nil
        }

        // Copy PCM data directly into AVAudioPCMBuffer memory
        guard let sourcePCMBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(frameCount)
        ) else {
            return nil
        }
        sourcePCMBuffer.frameLength = AVAudioFrameCount(frameCount)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: sourcePCMBuffer.mutableAudioBufferList
        )

        guard status == noErr else {
            logConversionWarning("Failed to copy PCM data from CMSampleBuffer: \(status)")
            return nil
        }

        // Normalize to Float32 + non-interleaved so writer and mixer receive stable buffers
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sourceFormat.sampleRate,
            channels: sourceFormat.channelCount,
            interleaved: false
        ) else {
            return nil
        }

        let needsConversion =
            sourceFormat.commonFormat != .pcmFormatFloat32 ||
            sourceFormat.isInterleaved ||
            sourceFormat.channelCount != targetFormat.channelCount ||
            sourceFormat.sampleRate != targetFormat.sampleRate

        guard needsConversion else {
            return sourcePCMBuffer
        }

        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            logConversionWarning("Failed to create AVAudioConverter for \(sourceFormat) -> \(targetFormat)")
            return nil
        }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let targetCapacity = max(AVAudioFrameCount(Double(frameCount) * ratio) + 1, 1)

        guard let targetBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: targetCapacity) else {
            return nil
        }

        var conversionError: NSError?
        var providedInput = false

        let conversionStatus = converter.convert(to: targetBuffer, error: &conversionError) { _, outStatus in
            if providedInput {
                outStatus.pointee = .noDataNow
                return nil
            }

            providedInput = true
            outStatus.pointee = .haveData
            return sourcePCMBuffer
        }

        if conversionStatus == .error || conversionError != nil {
            logConversionWarning("AVAudioConverter failed: \(conversionError?.localizedDescription ?? "unknown error")")
            return nil
        }

        if targetBuffer.frameLength == 0 {
            logConversionWarning("AVAudioConverter produced empty buffer")
            return nil
        }

        convertedBufferCount += 1
        if convertedBufferCount % 100 == 0 {
            print("🔊 Converted system audio buffers: \(convertedBufferCount)")
        }
        
        return targetBuffer
    }

    private func logConversionWarning(_ message: String) {
        conversionWarningCount += 1
        if conversionWarningCount <= 10 || conversionWarningCount % 100 == 0 {
            print("⚠️ \(message)")
        }
    }
}

// MARK: - Stream Delegate

/// Reports a stream that stopped by itself (display change, system stop, revoked permission).
private class SystemAudioStreamDelegate: NSObject, SCStreamDelegate {
    var onStop: ((SCStream, Error) -> Void)?

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop?(stream, error)
    }
}
