import Foundation
import AVFoundation

// Seams that let `AudioCaptureManager` run against fakes in unit tests. Production types conform without changes.

/// What the manager uses of `MicrophoneCapture`.
@MainActor
protocol MicCapturing: AnyObject {
    var recordingFormat: AVAudioFormat? { get }
    var inputLevel: Float { get }
    var onAudioBuffer: AudioBufferHandler? { get set }
    var onConfigurationChanged: (() -> Void)? { get set }
    var onEngineFailed: (() -> Void)? { get set }
    var onRecoveryChanged: ((Bool) -> Void)? { get set }
    func start() throws
    func stop()
    func sourceStale()
}

/// What the manager uses of `SystemAudioCapture`.
@MainActor
protocol SystemCapturing: AnyObject {
    var recordingFormat: AVAudioFormat? { get }
    var onAudioBuffer: AudioBufferHandler? { get set }
    var onStreamFailed: ((_ permanent: Bool) -> Void)? { get set }
    var onRecoveryChanged: ((Bool) -> Void)? { get set }
    func start() async throws
    func stop()
    func sourceStale()
}

/// What the manager uses of `AudioFileWriter`. `finalize()` comes from `WriterFinalizing`.
protocol TrackWriting: AnyObject, WriterFinalizing {
    var onWriteError: ((Error) -> Void)? { get set }
    var onFormatRejected: ((AudioFormatSpec) -> Void)? { get set }
    var framesWritten: Int64 { get }
    func start() throws
    func write(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime?)
    func anchor(sessionStartHost: TimeInterval)
    func allowLongGap(upTo limit: TimeInterval)
    func resetFormatRejection()
}

/// What the manager uses of `DefaultInputListener`. A test fires `onChange` to simulate a device event.
@MainActor
protocol InputListening: AnyObject {
    var onChange: (@MainActor () -> Void)? { get set }
    var isListening: Bool { get }
    func start()
    func stop()
}

/// Time sources of the manager. Callable from any thread (the buffer callbacks read `now`).
nonisolated protocol SessionClock: Sendable {
    /// Monotonic seconds (system uptime); drives the late-attach policies and recovery timestamps.
    var uptime: TimeInterval { get }
    /// Wall clock; drives buffer timestamps, the duration and the elapsed time of a loss.
    var now: Date { get }
    /// Host-clock seconds, the same clock as `AVAudioTime.seconds(forHostTime:)` (zero of the session timeline).
    var hostSeconds: TimeInterval { get }
}

nonisolated struct SystemSessionClock: SessionClock {
    init() {}
    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var now: Date { Date() }
    var hostSeconds: TimeInterval { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

extension MicrophoneCapture: MicCapturing {}
extension SystemAudioCapture: SystemCapturing {}
extension AudioFileWriter: TrackWriting {}
extension DefaultInputListener: InputListening {}
