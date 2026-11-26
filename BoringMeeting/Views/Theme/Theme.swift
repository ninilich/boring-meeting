import SwiftUI
import AppKit

/// SwiftUI facade over the pure `BMPalette` (spec 3.2). Light/dark and Increase Contrast come from the environment.
struct Theme: Equatable {
    let scheme: ColorScheme
    let increaseContrast: Bool

    private var bmScheme: BMScheme { scheme == .dark ? .dark : .light }

    func color(_ token: BMToken) -> Color {
        let v = BMPalette.value(token, scheme: bmScheme, increaseContrast: increaseContrast)
        return Color(.sRGB, red: v.r, green: v.g, blue: v.b, opacity: v.a)
    }

    func color(_ role: BMRole) -> Color {
        color(BMPalette.system(role, increaseContrast: increaseContrast))
    }

    func color(_ system: BMSystemColor) -> Color {
        Color(nsColor: Self.nsColor(system))
    }

    func fill(_ fill: SurfaceStyle.Fill) -> Color {
        switch fill {
        case .token(let token): return color(token)
        case .system(let system): return color(system)
        }
    }

    static func nsColor(_ system: BMSystemColor) -> NSColor {
        switch system {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .gray: return .systemGray
        case .green: return .systemGreen
        case .label: return .labelColor
        case .secondaryLabel: return .secondaryLabelColor
        case .tertiaryLabel: return .tertiaryLabelColor
        case .quaternaryLabel: return .quaternaryLabelColor
        case .separator: return .separatorColor
        case .windowBackground: return .windowBackgroundColor
        case .textBackground: return .textBackgroundColor
        }
    }

    // MARK: Record button gradients

    /// Colored 1 px border of the Start/Stop surfaces (neutral keeps the hairline).
    func border(for surface: RecordSurface) -> Color {
        switch surface {
        case .start: return color(.startBorder)
        case .stop: return color(.stopBorder)
        case .neutral: return color(.hairline)
        }
    }

    /// Glow color of the lift shadow; nil for the neutral (finishing) surface, which has no shadow.
    func glow(for surface: RecordSurface) -> Color? {
        switch surface {
        case .start: return color(.startGlow)
        case .stop: return color(.stopGlow)
        case .neutral: return nil
        }
    }

    func gradient(for surface: RecordSurface, flat: Bool) -> LinearGradient {
        let top: BMToken, bottom: BMToken
        switch surface {
        case .start: (top, bottom) = (.startTop, .startBottom)
        case .stop: (top, bottom) = (.stopTop, .stopBottom)
        case .neutral: (top, bottom) = (.neutralTop, .neutralBottom)
        }
        // Increase Contrast: flat fill = bottom stop.
        let colors = flat ? [color(bottom), color(bottom)] : [color(top), color(bottom)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }
}

private struct BMSurfaceModifier: ViewModifier {
    let kind: SurfaceKind
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let increased = contrast == .increased
        let theme = Theme(scheme: scheme, increaseContrast: increased)
        let style = SurfaceStyle.resolve(kind, reduceTransparency: reduceTransparency, increaseContrast: increased)
        let shape = RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
        content
            .background(shape.fill(theme.fill(style.fill)))
            .overlay {
                if style.borderPixels > 0 {
                    let width = style.borderPixels / max(displayScale, 1)
                    if kind == .banner {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Rectangle().fill(theme.color(.hairline)).frame(height: width)
                        }
                        .allowsHitTesting(false)
                    } else {
                        shape.strokeBorder(theme.color(.hairline), lineWidth: width)
                            .allowsHitTesting(false)
                    }
                }
            }
            .clipShape(shape)
    }
}

extension View {
    /// Fill, corner radius and Increase Contrast border of a shared surface kind (spec 3.3).
    func bmSurface(_ kind: SurfaceKind) -> some View {
        modifier(BMSurfaceModifier(kind: kind))
    }
}
