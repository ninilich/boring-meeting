import CoreGraphics

nonisolated enum RecordSurface: Equatable { case start, stop, neutral }
nonisolated enum WarningPlacement: Equatable { case none, column(width: CGFloat), iconColumn }

/// Pure layout/appearance resolver for the main window's Start/Stop button.
nonisolated struct RecordControlLayout: Equatable {
    static let height: CGFloat = 84
    static let gap: CGFloat = 8
    static let iconColumnWidth: CGFloat = 28
    static let fallbackThreshold: CGFloat = 250
    static let columnRange: ClosedRange<CGFloat> = 92...140

    var surface: RecordSurface
    var buttonWidth: CGFloat
    var height: CGFloat
    var warning: WarningPlacement
    var fillOpacity: Double
    var flatFill: Bool

    static func resolve(state: CompactRecorderState, controlWidth: CGFloat, isDark: Bool,
                        reduceTransparency: Bool, increaseContrast: Bool) -> RecordControlLayout {
        let surface: RecordSurface
        var isRecording = false
        switch state {
        case .idle, .starting, .interrupted: surface = .start
        case .recording: surface = .stop; isRecording = true
        case .finishing: surface = .neutral
        }

        // NaN / infinite widths behave like 0.
        let width = controlWidth.isFinite ? controlWidth : 0

        var warning = WarningPlacement.none
        var buttonWidth = max(0, width)
        if isRecording {
            if width < fallbackThreshold {
                warning = .iconColumn
                buttonWidth = max(0, width - gap - iconColumnWidth)
            } else {
                let column = min(max((width * 0.36).rounded(), columnRange.lowerBound), columnRange.upperBound)
                warning = .column(width: column)
                buttonWidth = width - gap - column
            }
        }

        return RecordControlLayout(surface: surface,
                                   buttonWidth: buttonWidth,
                                   height: height,
                                   warning: warning,
                                   fillOpacity: reduceTransparency ? 1.0 : (isDark ? 0.92 : 0.94),
                                   flatFill: increaseContrast)
    }
}
