import Foundation
import AVFoundation
@testable import BoringMeeting

// Fakes that let `AudioCaptureManager` run without devices, ScreenCaptureKit or the real writer.

/// Manually advanced clock. `elapsed` moves uptime, wall clock and host clock together.
nonisolated final class FakeClock: SessionClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _elapsed: TimeInterval = 0
    static let uptimeBase: TimeInterval = 1_000
    static let hostBase: TimeInterval = 5_000
    static let wallBase = Date(timeIntervalSince1970: 1_700_000_000)

    var elapsed: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return _elapsed }
        set { lock.lock(); _elapsed = newValue; lock.unlock() }
    }
    var uptime: TimeInterval { Self.uptimeBase + elapsed }
    var now: Date { Self.wallBase.addingTimeInterval(elapsed) }
    var hostSeconds: TimeInterval { Self.hostBase + elapsed }
}

nonisolated final class FakeInputProbe: InputDeviceProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var _hasDevice: Bool
    init(hasDevice: Bool) { _hasDevice = hasDevice }
    var hasDevice: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _hasDevice }
        set { lock.lock(); _hasDevice = newValue; lock.unlock() }
    }
    func hasDefaultInputDevice() -> Bool { hasDevice }
}

@MainActor
final class FakeInputListener: InputListening {
    var onChange: (@MainActor () -> Void)?
    private(set) var isListening = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    func start() { isListening = true; startCount += 1 }
    func stop() { isListening = false; stopCount += 1 }
    /// Simulates a default-input-device change.
    func fire() { onChange?() }
}

let fakeFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)

@MainActor
final class FakeMic: MicCapturing {
    var recordingFormat: AVAudioFormat? = fakeFormat
    var inputLevel: Float = 0
    var onAudioBuffer: AudioBufferHandler?
    var onConfigurationChanged: (() -> Void)?
    var onEngineFailed: (() -> Void)?
    var onRecoveryChanged: ((Bool) -> Void)?

    /// Errors for the next `start()` calls (nil = success); `defaultStartError` once the queue is empty.
    var startQueue: [Error?] = []
    var defaultStartError: Error?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var staleCount = 0
    /// Whether `onAudioBuffer` was already nil at the moment `stop()` was called.
    private(set) var handlerWasNilAtStop: [Bool] = []

    func start() throws {
        startCount += 1
        let error = startQueue.isEmpty ? defaultStartError : startQueue.removeFirst()
        if let error { throw error }
    }
    func stop() {
        stopCount += 1
        handlerWasNilAtStop.append(onAudioBuffer == nil)
    }
    func sourceStale() { staleCount += 1 }
}

@MainActor
final class FakeSystem: SystemCapturing {
    enum Behavior {
        case succeed
        case fail(Error)
        /// `start()` suspends until `completeSuspended` is called.
        case suspend
    }

    var recordingFormat: AVAudioFormat? = fakeFormat
    var onAudioBuffer: AudioBufferHandler?
    var onStreamFailed: ((_ permanent: Bool) -> Void)?
    var onRecoveryChanged: ((Bool) -> Void)?

    var queue: [Behavior] = []
    var defaultBehavior: Behavior = .succeed
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var staleCount = 0
    private(set) var handlerWasNilAtStop: [Bool] = []
    private var suspended: [CheckedContinuation<Void, Error>] = []
    var suspendedCount: Int { suspended.count }

    func start() async throws {
        startCount += 1
        let behavior = queue.isEmpty ? defaultBehavior : queue.removeFirst()
        switch behavior {
        case .succeed: return
        case .fail(let error): throw error
        case .suspend:
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                suspended.append(c)
            }
        }
    }
    func stop() {
        stopCount += 1
        handlerWasNilAtStop.append(onAudioBuffer == nil)
    }
    func sourceStale() { staleCount += 1 }

    /// Completes the oldest suspended `start()`.
    func completeSuspended(error: Error? = nil) {
        guard !suspended.isEmpty else { return }
        let c = suspended.removeFirst()
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}

/// Creates a real (header-only) CAF at its URL on `start()`; no audio is written unless the test sets `framesWritten`.
@MainActor
final class FakeTrackWriter: TrackWriting {
    let url: URL
    var onWriteError: ((Error) -> Void)?
    var onFormatRejected: ((AudioFormatSpec) -> Void)?
    var framesWritten: Int64 = 0
    var startError: Error?
    private(set) var startCount = 0
    private(set) var writeCount = 0
    private(set) var anchors: [TimeInterval] = []
    private(set) var longGaps: [TimeInterval] = []
    private(set) var resetRejectionCount = 0
    private(set) var finalizeCount = 0

    init(url: URL) { self.url = url }

    func start() throws {
        startCount += 1
        if let startError { throw startError }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
        ]
        // Creating and releasing the file writes a valid CAF header.
        _ = try AVAudioFile(forWriting: url, settings: settings)
    }
    func write(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime?) {
        writeCount += 1
        framesWritten += Int64(buffer.frameLength)
    }
    func anchor(sessionStartHost: TimeInterval) { anchors.append(sessionStartHost) }
    func allowLongGap(upTo limit: TimeInterval) { longGaps.append(limit) }
    func resetFormatRejection() { resetRejectionCount += 1 }
    func finalize() throws { finalizeCount += 1 }
}

struct FakeFailure: Error {}
