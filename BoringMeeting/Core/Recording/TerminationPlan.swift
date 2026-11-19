import Foundation

nonisolated enum TerminationAction: Equatable {
    case terminateNow, confirmThenFinalize, finalizeWithoutPrompt, waitForFinalize
}

nonisolated enum TerminationPlan {
    static let timeout: TimeInterval = 30

    static func decide(phase: RecordingPhase, isSystemQuit: Bool) -> TerminationAction {
        switch phase {
        case .idle: return .terminateNow
        case .starting, .recording: return isSystemQuit ? .finalizeWithoutPrompt : .confirmThenFinalize
        case .stopping: return .waitForFinalize
        }
    }

    /// True for shutdown, restart, logout (and power-off notification); false for a plain quit.
    static func isSystemQuit(reasonCode: UInt32?, powerOffNotified: Bool) -> Bool {
        if powerOffNotified { return true }
        guard let reasonCode else { return false }
        let systemReasons: Set<UInt32> = [
            fourCC("shut"), // kAEShutDown
            fourCC("rest"), // kAERestart
            fourCC("rlgo"), // kAEReallyLogOut
            fourCC("logo")  // kAELogOut
        ]
        return systemReasons.contains(reasonCode)
    }

    /// Big-endian packing of 4 ASCII characters.
    static func fourCC(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}

nonisolated struct OneShotFlag {
    private(set) var fired = false

    /// True only the first time.
    mutating func fire() -> Bool {
        if fired { return false }
        fired = true
        return true
    }
}
