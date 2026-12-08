import Foundation

/// Which capture sources are attached during a recording and since when the others are gone.
/// Times are seconds since the recording started.
nonisolated struct SourceAvailability: Equatable {
    enum State: Equatable {
        case attached
        case absent(since: TimeInterval, retry: Bool)
    }

    private(set) var microphone: State
    private(set) var systemAudio: State

    init(microphone: State, systemAudio: State) {
        self.microphone = microphone
        self.systemAudio = systemAudio
    }

    /// No-op when the source is already absent (the earlier `since` and its `retry` flag stay).
    mutating func markAbsent(_ source: CaptureSource, at elapsed: TimeInterval, retry: Bool) {
        guard state(source) == .attached else { return }
        set(.absent(since: elapsed, retry: retry), for: source)
    }

    mutating func markAttached(_ source: CaptureSource) {
        set(.attached, for: source)
    }

    func state(_ source: CaptureSource) -> State {
        switch source {
        case .microphone: return microphone
        case .systemAudio: return systemAudio
        }
    }

    var attached: Set<CaptureSource> {
        var result = Set<CaptureSource>()
        if microphone == .attached { result.insert(.microphone) }
        if systemAudio == .attached { result.insert(.systemAudio) }
        return result
    }

    /// Both absent: the moment the LAST source went away (the later `since`), else nil.
    var allAbsentSince: TimeInterval? {
        guard case let .absent(micSince, _) = microphone,
              case let .absent(systemSince, _) = systemAudio else { return nil }
        return max(micSince, systemSince)
    }

    private mutating func set(_ state: State, for source: CaptureSource) {
        switch source {
        case .microphone: microphone = state
        case .systemAudio: systemAudio = state
        }
    }
}

/// Decides when a recording with no source left gives up.
nonisolated enum AllLostPolicy {
    static let grace: TimeInterval = 120

    enum Decision: Equatable {
        case keepWaiting
        case stop(atElapsed: TimeInterval)
    }

    static func decide(_ availability: SourceAvailability, nowElapsed: TimeInterval,
                       grace: TimeInterval = AllLostPolicy.grace) -> Decision {
        guard let since = availability.allAbsentSince else { return .keepWaiting }
        return nowElapsed - since >= grace ? .stop(atElapsed: since) : .keepWaiting
    }
}
