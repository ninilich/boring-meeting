import Foundation

/// Pure state machine for attaching an audio source (microphone or system audio) that was absent at the start
/// or went away during the recording. One instance per source. Time is injected (seconds on any monotonic
/// clock). It never gives up while the recording runs: tries continue every `steadyInterval` after the backoff.
/// Only one try runs at a time; a device event during a try is remembered and handled right after it. After
/// `stop()` (or when the source is disabled) nothing is tried; a try that was in flight is reported through
/// `tryFinished`, and the capture it just started must be stopped (`stopStartedCapture`).
nonisolated struct LateAttachPolicy: Equatable {
    enum State: Equatable {
        case attached
        case waiting(until: TimeInterval, attempt: Int)
        case trying(attempt: Int, deviceEventPending: Bool)
        /// The source must not be re-attached (for example the user stopped screen sharing on purpose).
        case disabled
        case stopped
    }

    enum Action: Equatable {
        case none
        case schedule(at: TimeInterval)
        case tryNow
        /// A try finished after `stop()` or after the source was disabled: stop the capture it just started.
        case stopStartedCapture
    }

    /// Delays after the first, second and third failed try (or fast attach-and-die cycle).
    static let backoff: [TimeInterval] = [2, 5, 10]
    /// Delay between tries after the backoff is used up.
    static let steadyInterval: TimeInterval = 15
    /// Debounce for the first try and for a device event.
    static let settle: TimeInterval = 0.5
    /// A source that stayed attached this long resets the backoff.
    static let stableAfter: TimeInterval = 10

    private(set) var state: State
    /// Number of failed tries or fast attach-and-die cycles in a row (0 = next try after `settle`).
    private var failures = 0
    private var attachedAt: TimeInterval?
    private var lastNow: TimeInterval = 0
    /// A try was in flight when the policy was stopped or disabled.
    private var pendingStop = false

    init(startAbsent: Bool) {
        state = startAbsent ? .waiting(until: Self.settle, attempt: 0) : .attached
    }

    /// Policy of a source that was absent at the start: the start counts as its first (failed) try at `attemptedAt`,
    /// so the next try follows after the first backoff.
    static func startedAbsent(attemptedAt now: TimeInterval) -> LateAttachPolicy {
        var policy = LateAttachPolicy(startAbsent: true)
        _ = policy.deadlineReached(now: now)
        _ = policy.tryFinished(success: false, now: now)
        return policy
    }

    var isTrying: Bool {
        if case .trying = state { return true }
        return false
    }

    /// Delay before the try that follows `failures` unsuccessful rounds.
    static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return settle }
        let index = failures - 1
        return index < backoff.count ? backoff[index] : steadyInterval
    }

    /// The source went away. `retry == false` disables it for good (it never tries again).
    @discardableResult
    mutating func sourceLost(now: TimeInterval, retry: Bool) -> Action {
        let now = sanitized(now)
        switch state {
        case .stopped, .disabled:
            return .none
        case .attached:
            guard retry else {
                state = .disabled
                return .none
            }
            if let attachedAt, now - attachedAt >= Self.stableAfter {
                failures = 0
            } else if attachedAt != nil {
                failures += 1
            }
            attachedAt = nil
            let due = now + Self.delay(afterFailures: failures)
            state = .waiting(until: due, attempt: failures)
            return .schedule(at: due)
        case .waiting:
            if !retry { state = .disabled }
            return .none
        case .trying:
            if !retry {
                state = .disabled
                pendingStop = true
            }
            return .none
        }
    }

    /// A device event (default input changed, displays changed): try soon, debounced, never overlapping a try.
    mutating func deviceEvent(now: TimeInterval) -> Action {
        let now = sanitized(now)
        switch state {
        case .waiting(_, let attempt):
            let due = now + Self.settle
            state = .waiting(until: due, attempt: attempt)
            return .schedule(at: due)
        case .trying(let attempt, _):
            state = .trying(attempt: attempt, deviceEventPending: true)
            return .none
        case .attached, .disabled, .stopped:
            return .none
        }
    }

    mutating func deadlineReached(now: TimeInterval) -> Action {
        guard now.isFinite, case .waiting(let until, let attempt) = state, now >= until else { return .none }
        lastNow = now
        state = .trying(attempt: attempt, deviceEventPending: false)
        return .tryNow
    }

    /// `success` is true when the capture started.
    mutating func tryFinished(success: Bool, now: TimeInterval) -> Action {
        let now = sanitized(now)
        switch state {
        case .trying(_, let eventPending):
            if success {
                attachedAt = now
                state = .attached
                return .none
            }
            failures += 1
            let delay = eventPending ? Self.settle : Self.delay(afterFailures: failures)
            let due = now + delay
            state = .waiting(until: due, attempt: failures)
            return .schedule(at: due)
        case .stopped, .disabled:
            guard pendingStop else { return .none }
            pendingStop = false
            return success ? .stopStartedCapture : .none
        case .attached, .waiting:
            return .none
        }
    }

    /// Terminal. Every later event gives `.none`, except that a try in flight is stopped on `tryFinished`.
    @discardableResult
    mutating func stop() -> Action {
        pendingStop = pendingStop || isTrying
        state = .stopped
        return .none
    }

    /// Non-finite times are replaced by the last known good time, so a bad clock value cannot poison the schedule.
    private mutating func sanitized(_ now: TimeInterval) -> TimeInterval {
        if now.isFinite { lastNow = now }
        return lastNow
    }
}
