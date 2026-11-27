import Foundation

/// Pure state machine for re-attaching the microphone after an audio device change.
/// Time is injected (seconds on any monotonic clock). An event is never dropped: it can only move a deadline.
/// At most one restart runs at a time. After `stop()` nothing restarts.
nonisolated struct MicRestartCoalescer: Equatable {
    enum State: Equatable {
        case idle
        case waiting(until: TimeInterval, attempt: Int)
        case restarting(pending: Bool, attempt: Int)
        case stopped
    }

    enum Action: Equatable {
        case none
        case schedule(at: TimeInterval)
        case restartNow
        case giveUp
    }

    /// Debounce after the last event; also lets a Bluetooth route settle.
    static let settle: TimeInterval = 0.5
    /// Delays before the retries that follow a failed restart.
    static let backoff: [TimeInterval] = [0.5, 1.0, 2.0]
    /// A restart counts as successful only when its first buffer arrives within this time.
    static let verifyTimeout: TimeInterval = 1.5
    /// Total time from the first event after which the re-attach is given up.
    static let maxWindow: TimeInterval = 10.0

    private(set) var state: State = .idle
    private var firstEventAt: TimeInterval?

    /// True while waiting for a restart or while one is running.
    var isRecovering: Bool {
        switch state {
        case .waiting, .restarting: return true
        case .idle, .stopped: return false
        }
    }

    init() {}

    mutating func configChanged(now: TimeInterval) -> Action {
        switch state {
        case .idle:
            firstEventAt = now
            state = .waiting(until: now + Self.settle, attempt: 0)
            return .schedule(at: now + Self.settle)
        case .waiting(_, let attempt):
            // Already recovering after a failed attempt: events must not push the deadline out forever.
            if attempt > 0, let first = firstEventAt, now - first > Self.maxWindow {
                state = .idle
                firstEventAt = nil
                return .giveUp
            }
            state = .waiting(until: now + Self.settle, attempt: attempt)
            return .schedule(at: now + Self.settle)
        case .restarting(_, let attempt):
            state = .restarting(pending: true, attempt: attempt)
            return .none
        case .stopped:
            return .none
        }
    }

    /// The source delivers no buffers although no change event came. Starts a re-attach when idle, nothing otherwise.
    mutating func sourceStale(now: TimeInterval) -> Action {
        guard state == .idle else { return .none }
        return configChanged(now: now)
    }

    mutating func deadlineReached(now: TimeInterval) -> Action {
        guard case .waiting(let until, let attempt) = state, now >= until else { return .none }
        state = .restarting(pending: false, attempt: attempt)
        return .restartNow
    }

    mutating func restartFinished(success: Bool, now: TimeInterval) -> Action {
        guard case .restarting(let pending, let attempt) = state else { return .none }
        if success {
            if pending {
                firstEventAt = now
                state = .waiting(until: now + Self.settle, attempt: 0)
                return .schedule(at: now + Self.settle)
            }
            state = .idle
            firstEventAt = nil
            return .none
        }
        let windowExceeded = firstEventAt.map { now - $0 > Self.maxWindow } ?? false
        if attempt < Self.backoff.count, !windowExceeded {
            let deadline = now + Self.backoff[attempt]
            state = .waiting(until: deadline, attempt: attempt + 1)
            return .schedule(at: deadline)
        }
        state = .idle
        return .giveUp
    }

    /// Terminal. Every later event gives `.none`.
    mutating func stop() {
        state = .stopped
        firstEventAt = nil
    }
}
