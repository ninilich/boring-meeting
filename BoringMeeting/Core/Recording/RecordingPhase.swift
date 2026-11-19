import Foundation

/// Lifecycle phase of a recording. Pure value; AppDelegate owns the single instance.
nonisolated enum RecordingPhase: Equatable {
    case idle, starting, recording, stopping
}

nonisolated enum RecordingEvent: Equatable {
    case startRequested, startSucceeded, startFailed, stopRequested, stopFinished
}

nonisolated extension RecordingPhase {
    /// Transition table. Late and duplicate events leave the phase unchanged.
    static func next(_ phase: RecordingPhase, _ event: RecordingEvent) -> RecordingPhase {
        switch (phase, event) {
        case (.idle, .startRequested): return .starting
        case (.starting, .startSucceeded): return .recording
        case (.starting, .startFailed): return .idle
        case (.starting, .stopRequested): return .stopping
        case (.recording, .stopRequested): return .stopping
        case (.stopping, .startSucceeded): return .stopping
        case (.stopping, .startFailed): return .idle
        case (.stopping, .stopFinished): return .idle
        default: return phase
        }
    }

    var isActive: Bool { self != .idle }
    var showsAsRecording: Bool { self == .starting || self == .recording }
    var isFinalizing: Bool { self == .stopping }
}
