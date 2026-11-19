import Foundation

nonisolated enum StopFallbackDecision: Equatable {
    /// mixed.caf, or mic.caf when there is no system audio
    case useNormalFile, useMicOnly, fail
}

nonisolated enum StopFallback {
    static let minUsableBytes: Int64 = RecordingFolderPolicy.headerOnlyBytes

    /// systemExists: system.caf existed when stopping. mixSucceeded: mix finished without throwing.
    static func decide(systemExists: Bool, mixSucceeded: Bool, micBytes: Int64) -> StopFallbackDecision {
        if !systemExists {
            return micBytes >= minUsableBytes ? .useNormalFile : .fail
        }
        if mixSucceeded { return .useNormalFile }
        return micBytes >= minUsableBytes ? .useMicOnly : .fail
    }
}

nonisolated enum RecordingStopResult: Equatable {
    /// mixed.caf, or mic.caf when there was no system audio (normal)
    case saved(URL)
    /// mic.caf returned because the mix failed
    case savedMicOnlyAfterMixFailure(URL)
    /// nothing usable
    case failed
}
