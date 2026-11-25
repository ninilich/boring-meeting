nonisolated enum CompactMode: Equatable { case full, compact }

nonisolated enum CompactEvent: Equatable {
    case enterRequested            // toolbar, View menu, status menu
    case exitRequested             // panel Expand, "Show Recordings", View menu, Dock reopen
    case mainWindowBecameVisible   // window came back by another path
}

nonisolated enum MainWindowAction: Equatable { case none, show, hide }

nonisolated struct CompactEffects: Equatable {
    var panelVisible: Bool?        // nil = leave as is
    var mainWindow: MainWindowAction
    static let none = CompactEffects(panelVisible: nil, mainWindow: .none)
}

nonisolated extension CompactMode {
    static func next(_ mode: CompactMode, _ event: CompactEvent) -> (mode: CompactMode, effects: CompactEffects) {
        switch (mode, event) {
        case (.full, .enterRequested):
            return (.compact, CompactEffects(panelVisible: true, mainWindow: .hide))
        case (.compact, .enterRequested):
            return (.compact, CompactEffects(panelVisible: true, mainWindow: .none))
        case (.compact, .exitRequested):
            return (.full, CompactEffects(panelVisible: false, mainWindow: .show))
        case (.full, .exitRequested):
            return (.full, CompactEffects(panelVisible: nil, mainWindow: .show))
        case (.compact, .mainWindowBecameVisible):
            return (.full, CompactEffects(panelVisible: false, mainWindow: .none))
        case (.full, .mainWindowBecameVisible):
            return (.full, .none)
        }
    }
}
