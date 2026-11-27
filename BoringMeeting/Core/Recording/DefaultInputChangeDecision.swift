import Foundation

/// What to do when the system default input device changes (CoreAudio listener).
nonisolated enum DefaultInputChangeDecision: Equatable {
    case requestRestart, ignore

    static func decide(phase: RecordingPhase) -> DefaultInputChangeDecision {
        phase == .recording ? .requestRestart : .ignore
    }
}
