import CoreGraphics

nonisolated enum CompactButtonGlyph: Equatable { case recordDot, stopSquare }
nonisolated enum CompactRingStyle: Equatable { case plain, pulse, spinner, staticDashed }

nonisolated struct CompactAppearance: Equatable {
    enum Tint: Equatable { case record, neutral }
    var glyph: CompactButtonGlyph
    var glyphTint: Tint
    var ring: CompactRingStyle
    var stateDotBlinks: Bool
    var showsWarningBadge: Bool
    var usesMaterial: Bool             // false with Reduce Transparency
    var borderPixels: CGFloat          // 1 physical pixel normally, 2 with Increase Contrast
    var buttonOpacity: Double          // 1.0, 0.55 when disabled

    static func resolve(_ state: CompactRecorderState,
                        reduceMotion: Bool,
                        reduceTransparency: Bool,
                        increaseContrast: Bool) -> CompactAppearance {
        var a = CompactAppearance(glyph: .recordDot, glyphTint: .record, ring: .plain,
                                  stateDotBlinks: false, showsWarningBadge: false,
                                  usesMaterial: !reduceTransparency,
                                  borderPixels: increaseContrast ? 2 : 1,
                                  buttonOpacity: 1.0)
        switch state {
        case .idle:
            break
        case .starting:
            a.ring = reduceMotion ? .staticDashed : .spinner
        case .recording:
            a.glyph = .stopSquare
            a.ring = reduceMotion ? .plain : .pulse
            a.stateDotBlinks = !reduceMotion
        case .finishing:
            a.glyph = .stopSquare
            a.glyphTint = .neutral
            a.ring = reduceMotion ? .staticDashed : .spinner
            a.buttonOpacity = 0.55
        case .interrupted:
            a.showsWarningBadge = true
        }
        return a
    }
}
