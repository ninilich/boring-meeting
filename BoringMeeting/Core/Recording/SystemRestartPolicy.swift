import Foundation

/// Pure state machine for re-attaching the ScreenCaptureKit system-audio stream after it stopped or went quiet.
/// Time is injected (seconds on any monotonic clock). Events are coalesced: while a re-attach is waiting or
/// running, further stop events are absorbed, so two stream starts never overlap (overlapping SCK starts can
/// stall macOS for about 10 s). After `stop()` nothing restarts; a start that was in flight is reported through
/// `pendingStop`, and its stream is stopped when `startFinished` arrives.
nonisolated struct SystemRestartPolicy: Equatable {
    enum State: Equatable {
        case running
        case waiting(until: TimeInterval, attempt: Int)
        case starting(attempt: Int)
        case stopped
    }

    enum Action: Equatable {
        case none
        case schedule(at: TimeInterval)
        case startNow
        case giveUp
        /// A start finished after `stop()`: the freshly started stream must be stopped at once.
        case stopStartedStream
    }

    /// Delay before the first attempt after a stop event.
    static let settle: TimeInterval = 0.5
    /// Delays before the retries that follow a failed attempt (3 retries after the first attempt, then give up).
    static let backoff: [TimeInterval] = [1.0, 2.0, 4.0]
    /// An attempt counts as successful only when the first buffer of the new stream arrives within this time
    /// after the stream started.
    static let verifyTimeout: TimeInterval = 3.0

    /// SCStreamError codes (SCError.h, SCStreamErrorDomain, macOS SDK) that must NOT be retried because they
    /// mean the user or the system policy ended capture on purpose or capture is not allowed:
    ///  -3801 SCStreamErrorUserDeclined        (user chose not to authorize capture, e.g. permission denied)
    ///  -3803 SCStreamErrorMissingEntitlements (retrying cannot fix it)
    ///  -3817 SCStreamErrorUserStopped         (the user stopped the stream in the system UI)
    /// Restartable (retried): -3821 SCStreamErrorSystemStoppedStream (stopped by the system, for example after a
    /// display or output change), -3805 SCStreamErrorFailedApplicationConnectionInterrupted (replayd connection
    /// dropped), and every other or unknown code.
    static let nonRestartableCodes: Set<Int> = [-3801, -3803, -3817]

    static func isRestartable(code: Int?) -> Bool {
        guard let code else { return true }
        return !nonRestartableCodes.contains(code)
    }

    private(set) var state: State = .running
    /// True after `stop()` while a start was in flight (its stream is stopped on `startFinished`).
    private(set) var pendingStop = false
    private var startInFlight = false
    private var eventDuringStart = false

    init() {}

    /// True while waiting for an attempt or while one is running.
    var isRecovering: Bool {
        switch state {
        case .waiting, .starting: return true
        case .running, .stopped: return false
        }
    }

    /// The stream stopped with `code` (nil when the error is not an SCStream error). Not restartable -> giveUp.
    mutating func streamStopped(code: Int?, now: TimeInterval) -> Action {
        switch state {
        case .running:
            guard Self.isRestartable(code: code) else {
                state = .stopped
                return .giveUp
            }
            state = .waiting(until: now + Self.settle, attempt: 0)
            return .schedule(at: now + Self.settle)
        case .waiting(_, let attempt):
            guard Self.isRestartable(code: code) else {
                state = .stopped
                return .giveUp
            }
            // Debounce: the event is not dropped, it only moves the deadline.
            state = .waiting(until: now + Self.settle, attempt: attempt)
            return .schedule(at: now + Self.settle)
        case .starting:
            guard Self.isRestartable(code: code) else {
                state = .stopped
                pendingStop = startInFlight
                startInFlight = false
                return .giveUp
            }
            // Remembered: handled once the running attempt finishes (never a second overlapping start).
            eventDuringStart = true
            return .none
        case .stopped:
            return .none
        }
    }

    /// No buffer for too long although the stream did not report a stop: behaves like a restartable stop.
    mutating func sourceStale(now: TimeInterval) -> Action {
        guard state == .running else { return .none }
        return streamStopped(code: nil, now: now)
    }

    mutating func deadlineReached(now: TimeInterval) -> Action {
        guard case .waiting(let until, let attempt) = state, now >= until else { return .none }
        state = .starting(attempt: attempt)
        startInFlight = true
        eventDuringStart = false
        return .startNow
    }

    /// `success` is true only when the first buffer of the new stream arrived within `verifyTimeout`.
    mutating func startFinished(success: Bool, now: TimeInterval) -> Action {
        switch state {
        case .starting(let attempt):
            startInFlight = false
            if success {
                if eventDuringStart {
                    eventDuringStart = false
                    state = .waiting(until: now + Self.settle, attempt: 0)
                    return .schedule(at: now + Self.settle)
                }
                state = .running
                return .none
            }
            if attempt < Self.backoff.count {
                let deadline = now + Self.backoff[attempt]
                state = .waiting(until: deadline, attempt: attempt + 1)
                return .schedule(at: deadline)
            }
            state = .stopped
            return .giveUp
        case .stopped:
            guard pendingStop else { return .none }
            pendingStop = false
            return success ? .stopStartedStream : .none
        case .running, .waiting:
            return .none
        }
    }

    /// Terminal. Every later event gives `.none`, except that a start in flight is stopped on `startFinished`.
    @discardableResult
    mutating func stop() -> Action {
        pendingStop = startInFlight
        startInFlight = false
        state = .stopped
        return .none
    }
}
