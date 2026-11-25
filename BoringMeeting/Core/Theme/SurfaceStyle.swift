import CoreGraphics

nonisolated enum SurfaceKind: Equatable { case chromeBlock, contentBlock, banner, readingPane, codeChip }

nonisolated struct SurfaceStyle: Equatable {
    enum Fill: Equatable { case token(BMToken), system(BMSystemColor) }

    var fill: Fill
    var translucent: Bool
    var borderPixels: CGFloat
    var cornerRadius: CGFloat

    /// Borders: none in normal contrast, 1 physical pixel with Increase Contrast.
    /// Only `chromeBlock` is translucent, and not with Reduce Transparency.
    static func resolve(_ kind: SurfaceKind, reduceTransparency: Bool, increaseContrast: Bool) -> SurfaceStyle {
        let border: CGFloat = increaseContrast ? 1 : 0
        switch kind {
        case .chromeBlock:
            return SurfaceStyle(fill: reduceTransparency ? .system(.windowBackground) : .token(.tint),
                                translucent: !reduceTransparency,
                                borderPixels: border, cornerRadius: 12)
        case .contentBlock:
            return SurfaceStyle(fill: .token(.cardFill), translucent: false,
                                borderPixels: border, cornerRadius: 12)
        case .banner:
            return SurfaceStyle(fill: .token(.recordSoft), translucent: false,
                                borderPixels: border, cornerRadius: 0)
        case .readingPane:
            return SurfaceStyle(fill: .system(.textBackground), translucent: false,
                                borderPixels: border, cornerRadius: 8)
        case .codeChip:
            return SurfaceStyle(fill: .token(.chip), translucent: false,
                                borderPixels: border, cornerRadius: 6)
        }
    }
}
