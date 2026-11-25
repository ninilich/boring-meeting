import SwiftUI

/// Semantic color tokens of the compact recorder (spec 4.3). Light/dark resolved from `ColorScheme`.
struct CompactTheme {
    let scheme: ColorScheme
    let increaseContrast: Bool

    var record: Color { Color(nsColor: .systemRed) }
    var neutral: Color { Color(nsColor: .systemGray) }
    var warning: Color { Color(nsColor: .systemOrange) }
    var buttonFill: Color {
        scheme == .dark ? Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255).opacity(0.92)
                        : Color.white.opacity(0.92)
    }
    var ring: Color {
        if increaseContrast { return Color(nsColor: .labelColor).opacity(0.6) }
        return scheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.14)
    }
    var tint: Color { scheme == .dark ? Color.black.opacity(0.25) : Color.white.opacity(0.35) }
    var border: Color {
        if increaseContrast { return Color(nsColor: .labelColor).opacity(0.5) }
        return scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
    }
    var text: Color { Color(nsColor: .labelColor) }
    var caption: Color { Color(nsColor: increaseContrast ? .labelColor : .secondaryLabelColor) }
    var meterOn: Color { Color(nsColor: .systemGreen) }
    var meterOff: Color { Color(nsColor: increaseContrast ? .tertiaryLabelColor : .quaternaryLabelColor) }
    func chip(hover: Bool) -> Color {
        if scheme == .dark { return Color.white.opacity(hover ? 0.20 : 0.12) }
        return Color.black.opacity(hover ? 0.12 : 0.07)
    }
}

/// Round record/stop button (spec 4.2). Pure presentation: no knowledge of recording managers.
struct CompactRecordButton: View {
    let state: CompactRecorderState
    let appearance: CompactAppearance
    let metrics: CompactMetrics
    let theme: CompactTheme
    let reduceMotion: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                CompactRingView(style: appearance.ring, metrics: metrics, theme: theme,
                                tint: appearance.glyphTint == .record ? theme.record : theme.neutral)
                Circle()
                    .fill(theme.buttonFill)
                    .overlay(Circle().fill((theme.scheme == .dark ? Color.white : Color.black).opacity(hovering && state.isPrimaryEnabled ? 0.06 : 0)))
                    .frame(width: metrics.recordDisc, height: metrics.recordDisc)
                glyph
            }
            .frame(width: metrics.recordHit, height: metrics.recordHit)
            .contentShape(Circle())
        }
        .buttonStyle(CompactPressStyle())
        .disabled(!state.isPrimaryEnabled)
        .opacity(appearance.buttonOpacity)
        .onHover { hovering = $0 }
        .accessibilityLabel(state.buttonAccessibilityLabel)
        .accessibilityValue(state.accessibilityValue)
    }

    private var glyph: some View {
        let isStop = appearance.glyph == .stopSquare
        let size = isStop ? metrics.stopGlyph : metrics.dotGlyph
        let corner = isStop ? metrics.stopGlyphCorner : metrics.dotGlyph / 2
        let color = appearance.glyphTint == .record ? theme.record : theme.neutral
        let morph: Animation = reduceMotion ? .easeInOut(duration: 0.15)
                                            : .spring(response: 0.3, dampingFraction: 0.8)
        return RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .scaleEffect(state == .starting ? 0.85 : 1)
            .animation(morph, value: isStop)
            .animation(morph, value: state == .starting)
    }
}

private struct CompactPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// Ring around the disc: plain, soft pulse, spinner arc, or static dashed (Reduce Motion).
private struct CompactRingView: View {
    let style: CompactRingStyle
    let metrics: CompactMetrics
    let theme: CompactTheme
    let tint: Color

    @State private var phase: Double = 0   // 0...1, driven by repeating animations

    var body: some View {
        let d = metrics.recordDisc
        // Grows by `pulseSpread` in diameter (40 -> ~47 pt at 1.0); never reaches the capsule edge.
        let maxDiameter = min(d + metrics.pulseSpread, metrics.panelSize.height - 2 * CGFloat(metrics.scale))
        let pulse = d + (maxDiameter - d) * phase
        ZStack {
            switch style {
            case .plain:
                Circle().strokeBorder(theme.ring, lineWidth: metrics.ringStroke)
            case .pulse:
                Circle().strokeBorder(theme.ring, lineWidth: metrics.ringStroke)
                Circle()
                    .fill(tint.opacity(0.35 * (1 - phase)))
                    .frame(width: pulse, height: pulse)
            case .spinner:
                Circle().strokeBorder(theme.ring, lineWidth: metrics.ringStroke)
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(tint, style: StrokeStyle(lineWidth: metrics.ringStroke, lineCap: .round))
                    .rotationEffect(.degrees(360 * phase))
                    .padding(metrics.ringStroke / 2)
            case .staticDashed:
                Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: metrics.ringStroke,
                                                               dash: [3 * metrics.scale, 3 * metrics.scale]))
            }
        }
        .frame(width: d, height: d)
        .task(id: style) {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { phase = 0 }
            // Start the loop on the next tick so the reset is committed first (spinner starts from 0).
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            switch style {
            case .pulse:
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
            case .spinner:
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { phase = 1 }
            case .plain, .staticDashed:
                break
            }
        }
        .accessibilityHidden(true)
    }
}

/// Five level bars (spec 4.1). `level` is 0...1; lit count comes from `LevelMeter`.
struct CompactLevelBars: View {
    let level: Double
    let metrics: CompactMetrics
    let theme: CompactTheme
    var animated: Bool = true

    private static let count = 5
    private static let heights: [CGFloat] = [0.4, 0.55, 0.7, 0.85, 1.0]

    var body: some View {
        let lit = LevelMeter.litBars(level, bars: Self.count)
        HStack(alignment: .bottom, spacing: metrics.barGap) {
            ForEach(0..<Self.count, id: \.self) { i in
                Capsule()
                    .fill(i < lit ? theme.meterOn : theme.meterOff)
                    .frame(width: metrics.barWidth, height: metrics.barMaxHeight * Self.heights[i])
            }
        }
        .frame(height: metrics.barMaxHeight, alignment: .bottom)
        .animation(animated ? .easeOut(duration: 0.08) : nil, value: lit)
        .accessibilityHidden(true)
    }
}
