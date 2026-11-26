import SwiftUI

/// Main-window Start/Stop control (spec 2, layout S). The whole 72 pt rounded rectangle is ONE button; the
/// device warning is a sibling column outside its hit area and only shown while recording.
/// Pure presentation: no knowledge of recording managers.
struct StartStopButton: View {
    let state: CompactRecorderState
    /// Seconds since the recording started (formatted with `RecordingTimeFormat.mainTimer`).
    let elapsed: TimeInterval
    /// 0...1, already normalized (`LevelMeter.normalized`).
    var level: Double = 0
    /// Width available to the whole control (sidebar width - 20). Layout math uses this, not the view's proposal.
    let controlWidth: CGFloat
    /// nil = read Reduce Motion / Reduce Transparency / Increase Contrast from the environment.
    var accessibilityOverride: CompactAccessibilityFlags?
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var envReduceTransparency
    @Environment(\.colorSchemeContrast) private var envContrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    @State private var hovering = false
    @State private var showWarningPopover = false

    static let warningShort = "Keep mic and audio output unchanged while recording."
    static let warningFull = "Do not switch microphone, headphones, or audio output during recording — this may stop recording."

    private static let cornerRadius: CGFloat = 16
    /// Disc 44 pt (hit 48): the compact metrics scaled by 1.1 drive the ring/spinner/pulse geometry.
    private static let metrics = CompactMetrics(scale: 1.1)
    private static let disc: CGFloat = 44
    private static let hit: CGFloat = 48

    private var flags: CompactAccessibilityFlags {
        accessibilityOverride ?? CompactAccessibilityFlags(reduceMotion: envReduceMotion,
                                                           reduceTransparency: envReduceTransparency,
                                                           increaseContrast: envContrast == .increased)
    }

    var body: some View {
        let f = flags
        let layout = RecordControlLayout.resolve(state: state, controlWidth: controlWidth,
                                                 isDark: colorScheme == .dark,
                                                 reduceTransparency: f.reduceTransparency,
                                                 increaseContrast: f.increaseContrast)
        let appearance = CompactAppearance.resolve(state, reduceMotion: f.reduceMotion,
                                                   reduceTransparency: f.reduceTransparency,
                                                   increaseContrast: f.increaseContrast)
        let theme = Theme(scheme: colorScheme, increaseContrast: f.increaseContrast)

        HStack(spacing: RecordControlLayout.gap) {
            mainButton(layout: layout, appearance: appearance, theme: theme, flags: f)
                .frame(width: layout.buttonWidth, height: layout.height)
            warningView(layout: layout, theme: theme)
        }
        .frame(width: max(controlWidth, 0), height: layout.height, alignment: .leading)
        .animation(f.reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.warning)
        .dynamicTypeSize(.large)
    }

    // MARK: Button

    private func mainButton(layout: RecordControlLayout, appearance: CompactAppearance,
                            theme: Theme, flags f: CompactAccessibilityFlags) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let border = appearance.borderPixels / max(displayScale, 1)
        let ctheme = CompactTheme(scheme: colorScheme, increaseContrast: f.increaseContrast)
        return Button(action: action) {
            HStack(spacing: 12) {
                disc(appearance: appearance, theme: ctheme, readyRing: theme.color(.readyRing),
                     reduceMotion: f.reduceMotion)
                textColumn(theme: theme, flags: f)
                Spacer(minLength: 0)
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                // Lift shadow on the background shape only (never on text); kept under Reduce Transparency
                // and Increase Contrast. No shadow for the neutral (finishing) surface.
                let dark = colorScheme == .dark
                let fill = shape.fill(theme.gradient(for: layout.surface, flat: layout.flatFill))
                    .opacity(layout.fillOpacity)
                if let glow = theme.glow(for: layout.surface) {
                    fill
                        .shadow(color: .black.opacity(dark ? 0.40 : 0.08), radius: 1, x: 0, y: 1)
                        .shadow(color: glow, radius: 5, x: 0, y: dark ? 0 : 3)
                } else {
                    fill
                }
            }
            .overlay {
                if !layout.flatFill {
                    // Inner top highlight: 1 pt line just inside the hairline.
                    shape.inset(by: border)
                        .strokeBorder(LinearGradient(colors: [theme.color(.buttonHighlight), .clear],
                                                     startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25)),
                                      lineWidth: 1)
                }
            }
            .overlay {
                shape.fill(Color.white.opacity(hovering && state.isPrimaryEnabled
                                               ? (colorScheme == .dark ? 0.04 : 0.06) : 0))
            }
            .overlay {
                shape.strokeBorder(theme.border(for: layout.surface), lineWidth: border)
            }
            .contentShape(shape)
        }
        .buttonStyle(StartStopPressStyle(reduceMotion: f.reduceMotion, cornerRadius: Self.cornerRadius))
        .disabled(!state.isPrimaryEnabled)
        .opacity(appearance.buttonOpacity)
        .onHover { hovering = $0 }
        .animation(f.reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.25), value: layout.surface)
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(state.buttonAccessibilityLabel)
        .accessibilityValue(accessibilityValue)
    }

    private func disc(appearance: CompactAppearance, theme: CompactTheme, readyRing: Color, reduceMotion: Bool) -> some View {
        let m = Self.metrics
        let isStop = appearance.glyph == .stopSquare
        let size: CGFloat = isStop ? 18 : 20
        let corner: CGFloat = isStop ? 4.5 : 10
        let tint = appearance.glyphTint == .record ? theme.record : theme.neutral
        let morph: Animation = reduceMotion ? .easeInOut(duration: 0.15)
                                            : .spring(response: 0.3, dampingFraction: 0.8)
        return ZStack {
            if state == .idle {
                // Static "ready" ring (no animation, so Reduce Motion changes nothing).
                Circle().strokeBorder(readyRing, lineWidth: 2.5)
                    .frame(width: Self.disc, height: Self.disc)
            } else {
                CompactRingView(style: appearance.ring, metrics: m, theme: theme, tint: tint)
            }
            Circle().fill(theme.buttonFill).frame(width: Self.disc, height: Self.disc)
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(tint)
                .frame(width: size, height: size)
                .scaleEffect(state == .starting ? 0.85 : 1)
                .animation(morph, value: isStop)
                .animation(morph, value: state == .starting)
            if appearance.showsWarningBadge {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.warning)
                    .offset(x: 16, y: -16)
            }
        }
        .frame(width: Self.hit, height: Self.hit)
    }

    @ViewBuilder
    private func textColumn(theme: Theme, flags f: CompactAccessibilityFlags) -> some View {
        let text = theme.color(.text)
        let caption = theme.color(.caption)
        VStack(alignment: .leading, spacing: 3) {
            switch state {
            case .idle:
                line1("Start Recording", color: text)
                keyChip("⌘N", theme: theme)
            case .starting:
                line1("Starting…", color: text)
                line2("Click to cancel", color: caption)
            case .recording:
                Text(RecordingTimeFormat.mainTimer(elapsed))
                    .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                HStack(spacing: 8) {
                    LevelBars(level: level, onColor: theme.color(.success), offColor: theme.color(.meterOff),
                              animated: !f.reduceMotion)
                    Text("Stop").font(.system(size: 11)).foregroundStyle(caption).lineLimit(1)
                }
            case .finishing:
                line1("Finishing…", color: text)
                line2("Saving the recording", color: caption)
            case .interrupted(let message):
                line1("Start Recording", color: text)
                Text(message.isEmpty ? "Stopped" : "Stopped: \(message)")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.color(.warning))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func line1(_ s: String, color: Color) -> some View {
        Text(s).font(.system(size: 17, weight: .semibold)).foregroundStyle(color).lineLimit(1)
    }

    private func keyChip(_ s: String, theme: Theme) -> some View {
        Text(s)
            .font(.system(size: 12))
            .foregroundStyle(theme.color(.caption))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.color(.chip)))
    }

    private func line2(_ s: String, color: Color) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(color).lineLimit(1)
    }

    // MARK: Warning column (outside the button)

    @ViewBuilder
    private func warningView(layout: RecordControlLayout, theme: Theme) -> some View {
        switch layout.warning {
        case .none:
            EmptyView()
        case .column(let width):
            HStack(alignment: .top, spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.color(.warning))
                Text(Self.warningShort)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.color(.caption))
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: width, height: layout.height, alignment: .leading)
            .help(Self.warningFull)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.warningFull)
            .transition(.opacity)
        case .iconColumn:
            // Fallback below 250 pt: icon only; a click shows the full text. Not part of the main button.
            Button { showWarningPopover = true } label: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.color(.warning))
                    .frame(width: RecordControlLayout.iconColumnWidth, height: layout.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showWarningPopover) {
                Text(Self.warningFull)
                    .font(.callout)
                    .frame(width: 220)
                    .padding(12)
            }
            .help(Self.warningFull)
            .accessibilityLabel(Self.warningFull)
            .transition(.opacity)
        }
    }

    // MARK: Accessibility text

    private var phase: RecordingPhase {
        switch state {
        case .idle, .interrupted: return .idle
        case .starting: return .starting
        case .recording: return .recording
        case .finishing: return .stopping
        }
    }

    private var accessibilityValue: String {
        if case .interrupted(let message) = state {
            return message.isEmpty ? "Stopped" : "Stopped: \(message)"
        }
        return MeetingAccessibility.recordingButtonValue(phase: phase, elapsed: RecordingTimeFormat.mainTimer(elapsed))
    }

    private var helpText: String {
        if case .interrupted(let message) = state, !message.isEmpty { return "Stopped: \(message)" }
        return ""
    }
}

/// Five level bars, 4 pt wide, gap 2, max 14 pt (spec 2.2; the compact bars are 3/2/10).
private struct LevelBars: View {
    let level: Double
    let onColor: Color
    let offColor: Color
    let animated: Bool

    private static let heights: [CGFloat] = [0.4, 0.55, 0.7, 0.85, 1.0]

    var body: some View {
        let lit = LevelMeter.litBars(level, bars: Self.heights.count)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<Self.heights.count, id: \.self) { i in
                Capsule()
                    .fill(i < lit ? onColor : offColor)
                    .frame(width: 4, height: 14 * Self.heights[i])
            }
        }
        .frame(height: 14, alignment: .bottom)
        .animation(animated ? .easeOut(duration: 0.08) : nil, value: lit)
        .accessibilityHidden(true)
    }
}

/// Pressed: scale 0.98; Reduce Motion: darken 4%, no scale.
private struct StartStopPressStyle: ButtonStyle {
    let reduceMotion: Bool
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if reduceMotion && configuration.isPressed {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color.black.opacity(0.04))
                }
            }
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

#if DEBUG
private struct StartStopPreviewGrid: View {
    let scheme: ColorScheme
    let width: CGFloat
    var flags: CompactAccessibilityFlags?

    private let states: [(String, CompactRecorderState, Double)] = [
        ("idle", .idle, 0), ("starting", .starting, 0),
        ("recording", .recording(elapsed: "12:37"), 757),
        ("recording 1h", .recording(elapsed: "1:00:00"), 3600),
        ("recording 99h", .recording(elapsed: "99:59:59"), 359_999),
        ("finishing", .finishing, 0),
        ("interrupted", .interrupted(message: "Audio device or microphone change was detected."), 0),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(states, id: \.0) { item in
                StartStopButton(state: item.1, elapsed: item.2, level: 0.6, controlWidth: width,
                                accessibilityOverride: flags, action: {})
            }
        }
        .padding(10)
        .frame(width: width + 20)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, scheme)
    }
}

#Preview("Light 270") { StartStopPreviewGrid(scheme: .light, width: 270) }
#Preview("Dark 270") { StartStopPreviewGrid(scheme: .dark, width: 270) }
#Preview("Light 380") { StartStopPreviewGrid(scheme: .light, width: 380) }
#Preview("Dark 380") { StartStopPreviewGrid(scheme: .dark, width: 380) }
#Preview("Narrow 230 (icon fallback)") { StartStopPreviewGrid(scheme: .light, width: 230) }
#Preview("Reduce Transparency 270 light") {
    StartStopPreviewGrid(scheme: .light, width: 270, flags: CompactAccessibilityFlags(reduceTransparency: true))
}
#Preview("Reduce Transparency 270 dark") {
    StartStopPreviewGrid(scheme: .dark, width: 270, flags: CompactAccessibilityFlags(reduceTransparency: true))
}
#Preview("Increase Contrast 270 light") {
    StartStopPreviewGrid(scheme: .light, width: 270, flags: CompactAccessibilityFlags(increaseContrast: true))
}
#Preview("Increase Contrast 270 dark") {
    StartStopPreviewGrid(scheme: .dark, width: 270, flags: CompactAccessibilityFlags(increaseContrast: true))
}
#Preview("Reduce Motion 270") {
    StartStopPreviewGrid(scheme: .light, width: 270, flags: CompactAccessibilityFlags(reduceMotion: true))
}
#endif
