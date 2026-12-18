import Foundation

/// State of the main window as far as auto-compact cares.
nonisolated enum MainWindowState: Equatable {
    case none, hidden, visible, miniaturized, fullScreen
}

nonisolated struct AutoCompactContext: Equatable {
    var enabled: Bool
    var mode: CompactMode
    var phase: RecordingPhase
    var terminationPending: Bool
    var mainWindow: MainWindowState
    var mainWindowHasSheet: Bool
}

nonisolated enum AutoCompactDecision: Equatable { case none, enter }

nonisolated enum AutoCompactPolicy {
    /// Decides whether a successfully started recording should switch the app to compact mode.
    static func onRecordingStarted(_ c: AutoCompactContext) -> AutoCompactDecision {
        guard c.enabled,
              c.mode == .full,
              c.phase == .recording,
              !c.terminationPending,
              c.mainWindow != .fullScreen,
              !c.mainWindowHasSheet
        else { return .none }
        return .enter
    }
}
