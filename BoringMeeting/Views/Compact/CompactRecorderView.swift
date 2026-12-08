import SwiftUI

/// Accessibility flags for previews and tests; production reads the real environment.
struct CompactAccessibilityFlags: Equatable {
    var reduceMotion = false
    var reduceTransparency = false
    var increaseContrast = false
}

/// Capsule layout of the compact recorder. Plain inputs only: the panel shell owns the window,
/// material and wiring.
struct CompactRecorderView: View {
    let state: CompactRecorderState
    /// 0...1, already normalized (`LevelMeter.normalized`).
    let level: Double
    let metrics: CompactMetrics
    /// nil = read Reduce Motion / Reduce Transparency / Increase Contrast from the environment.
    var accessibilityOverride: CompactAccessibilityFlags?
    /// false: no material, tint, hairline or clip; the panel shell (NSVisualEffectView) provides them.
    var showsChrome: Bool = true
    /// Reconnecting or a source missing: while recording, a short caption replaces the level bars.
    var hint: SourceHint?
    let onPrimary: () -> Void
    let onExpand: () -> Void

    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    @Environment(\.colorSchemeContrast) private var envContrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    @State private var blinkOn = true
    @State private var expandHover = false

    private var flags: CompactAccessibilityFlags {
        accessibilityOverride ?? CompactAccessibilityFlags(reduceMotion: envReduceMotion,
                                                           reduceTransparency: envReduceTransparency,
                                                           increaseContrast: envContrast == .increased)
    }

    var body: some View {
        let f = flags
        let appearance = CompactAppearance.resolve(state, reduceMotion: f.reduceMotion,
                                                   reduceTransparency: f.reduceTransparency,
                                                   increaseContrast: f.increaseContrast)
        let theme = CompactTheme(scheme: colorScheme, increaseContrast: f.increaseContrast)
        let row = metrics.snappedRow(backingScale: displayScale)
        let height = CompactMetrics.snapped(metrics.panelSize.height, backingScale: displayScale)
        let border = appearance.borderPixels / max(displayScale, 1)

        HStack(spacing: 0) {
            CompactRecordButton(state: state, appearance: appearance, metrics: metrics, theme: theme,
                                reduceMotion: f.reduceMotion, action: onPrimary)
                .frame(width: row.recordHit, height: row.recordHit)
                .padding(.leading, row.leadingInset)
            indicator(appearance: appearance, theme: theme)
                .frame(width: row.indicatorWidth, alignment: .leading)
                .padding(.leading, row.gapAfterButton)
            expandButton(theme: theme)
                .padding(.leading, row.gapBeforeExpand)
            Spacer(minLength: 0)
        }
        .frame(width: row.panelWidth, height: height)
        .modifier(ChromeModifier(enabled: showsChrome,
                                 background: placeholderBackground(appearance: appearance, theme: theme, flags: f),
                                 border: theme.border, borderWidth: border))
        // Pinned: type scales only through `metrics`, never with Dynamic Type.
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("BoringMeeting compact recorder")
    }

    // MARK: Background

    /// Placeholder: the real panel uses an NSVisualEffectView with a capsule mask behind this
    /// view. Here `Material` stands in, or an opaque color with Reduce Transparency.
    @ViewBuilder
    private func placeholderBackground(appearance: CompactAppearance, theme: CompactTheme,
                                       flags: CompactAccessibilityFlags) -> some View {
        let shared = Theme(scheme: colorScheme, increaseContrast: flags.increaseContrast)
        let fill = CompactCapsuleFill.resolve(state: state, reduceTransparency: flags.reduceTransparency,
                                              increaseContrast: flags.increaseContrast)
        switch fill {
        case .materialTint(let token):
            ZStack { Capsule().fill(.regularMaterial); Capsule().fill(shared.color(token)) }
        case .opaqueToken(let token):
            Capsule().fill(shared.color(token))
        case .opaqueSystem(let system):
            Capsule().fill(shared.color(system))
        }
    }

    // MARK: Indicator column

    @ViewBuilder
    private func indicator(appearance: CompactAppearance, theme: CompactTheme) -> some View {
        let content = VStack(alignment: .leading, spacing: 2 * metrics.scale) {
            HStack(spacing: 5 * metrics.scale) {
                if appearance.showsWarningBadge {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: metrics.warningSymbolSize))
                        .foregroundStyle(theme.warning)
                } else {
                    stateDot(appearance: appearance, theme: theme)
                }
                Text(state.timerText)
                    .font(.system(size: metrics.timerFontSize, weight: .semibold, design: .rounded)
                        .monospacedDigit())
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)   // deliberate exception to fixed type: keeps H:MM:SS inside the 64 pt column
            }
            .frame(height: metrics.timerFontSize * 1.25)
            if state.showsLevel, let hint {
                Text(ReconnectHint.caption(hint, compact: true))
                    .font(.system(size: metrics.captionFontSize))
                    .foregroundStyle(theme.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)   // same exception as the timer: "No system audio" must fit the 64 pt column
                    .frame(height: metrics.barMaxHeight, alignment: .leading)
            } else if state.showsLevel {
                CompactLevelBars(level: level, metrics: metrics, theme: theme, animated: !flags.reduceMotion)
            } else {
                Text(state.statusCaption)
                    .font(.system(size: metrics.captionFontSize,
                                  weight: appearance.showsWarningBadge ? .semibold : .regular))
                    .foregroundStyle(appearance.showsWarningBadge ? theme.warning : theme.caption)
                    .lineLimit(1)
                    .frame(height: metrics.barMaxHeight, alignment: .leading)
            }
        }
        if case .interrupted = state {
            Button(action: onExpand) { content.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("Recording stopped. Show details")
                .accessibilityHint("Opens the recordings window")
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
        }
    }

    /// The state label plus the full hint text, so VoiceOver reads what the compact caption shows.
    private var accessibilityText: String {
        guard state.showsLevel, let hint else { return state.accessibilityLabel }
        return state.accessibilityLabel + ". " + ReconnectHint.caption(hint, compact: false)
    }

    private func stateDot(appearance: CompactAppearance, theme: CompactTheme) -> some View {
        let color: Color = {
            if case .recording = state { return theme.record }
            return theme.neutral
        }()
        return Circle()
            .fill(color)
            .frame(width: metrics.stateDot, height: metrics.stateDot)
            .opacity(appearance.stateDotBlinks && !blinkOn ? 0.25 : 1)
            .task(id: appearance.stateDotBlinks) {
                blinkOn = true
                guard appearance.stateDotBlinks else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    withAnimation(.easeInOut(duration: 0.2)) { blinkOn.toggle() }
                }
            }
    }

    // MARK: Expand

    private func expandButton(theme: CompactTheme) -> some View {
        Button(action: onExpand) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: metrics.expandSymbolSize, weight: .semibold))
                .foregroundStyle(theme.text)
                .frame(width: metrics.expandHit, height: metrics.expandHit)
                .background(Circle().fill(theme.chip(hover: expandHover)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { expandHover = $0 }
        .accessibilityLabel("Exit Compact Mode")
        .accessibilityHint("Shows the recordings window")
    }
}

private struct ChromeModifier<Background: View>: ViewModifier {
    let enabled: Bool
    let background: Background
    let border: Color
    let borderWidth: CGFloat

    func body(content: Content) -> some View {
        if enabled {
            content
                .background(background)
                .overlay(Capsule().strokeBorder(border, lineWidth: borderWidth))
                .clipShape(Capsule())
        } else {
            content
        }
    }
}

// MARK: - Previews

#if DEBUG
private let previewStates: [(String, CompactRecorderState)] = [
    ("idle", .idle), ("starting", .starting), ("recording", .recording(elapsed: "12:37")),
    ("recording h", .recording(elapsed: "1:02:03")), ("finishing", .finishing),
    ("interrupted", .interrupted(message: "Microphone disconnected")),
]

private struct CompactPreviewGrid: View {
    let scale: Double
    let scheme: ColorScheme
    var flags: CompactAccessibilityFlags?

    var body: some View {
        let m = CompactMetrics(scale: scale)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(previewStates, id: \.0) { name, state in
                CompactRecorderView(state: state, level: 0.6, metrics: m, accessibilityOverride: flags,
                                    onPrimary: {}, onExpand: {})
            }
        }
        .padding(16)
        .background(scheme == .dark ? Color.gray.opacity(0.4) : Color.blue.opacity(0.15))
        .environment(\.colorScheme, scheme)
    }
}

#Preview("No chrome over checkerboard") {
    let m = CompactMetrics(scale: 1.0)
    return ZStack {
        Canvas { ctx, size in
            for x in 0..<Int(size.width / 12) + 1 {
                for y in 0..<Int(size.height / 12) + 1 where (x + y) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x * 12, y: y * 12, width: 12, height: 12)), with: .color(.gray.opacity(0.4)))
                }
            }
        }
        CompactRecorderView(state: .recording(elapsed: "12:37"), level: 0.6, metrics: m, showsChrome: false,
                            onPrimary: {}, onExpand: {})
    }
    .frame(width: 220, height: 90)
}
#Preview("Light 1.0") { CompactPreviewGrid(scale: 1.0, scheme: .light) }
#Preview("Dark 1.0") { CompactPreviewGrid(scale: 1.0, scheme: .dark) }
#Preview("Light 1.5") { CompactPreviewGrid(scale: 1.5, scheme: .light) }
#Preview("Dark 1.5") { CompactPreviewGrid(scale: 1.5, scheme: .dark) }
#Preview("Light 2.0") { CompactPreviewGrid(scale: 2.0, scheme: .light) }
#Preview("Dark 2.0") { CompactPreviewGrid(scale: 2.0, scheme: .dark) }
#Preview("Light 3.0") { CompactPreviewGrid(scale: 3.0, scheme: .light) }
#Preview("Dark 3.0") { CompactPreviewGrid(scale: 3.0, scheme: .dark) }
#Preview("Increase Contrast, Light") {
    CompactPreviewGrid(scale: 1.0, scheme: .light, flags: CompactAccessibilityFlags(increaseContrast: true))
}
#Preview("Reduce Transparency, Dark") {
    CompactPreviewGrid(scale: 1.0, scheme: .dark, flags: CompactAccessibilityFlags(reduceTransparency: true))
}
#Preview("Reduce Motion + Transparency, Light") {
    CompactPreviewGrid(scale: 1.0, scheme: .light,
                       flags: CompactAccessibilityFlags(reduceMotion: true, reduceTransparency: true))
}
#Preview("Increase Contrast, Dark") {
    CompactPreviewGrid(scale: 1.0, scheme: .dark, flags: CompactAccessibilityFlags(increaseContrast: true))
}
#endif
