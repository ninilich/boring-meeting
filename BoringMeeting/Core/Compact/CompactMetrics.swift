import CoreGraphics

nonisolated enum CompactScale {
    static let range: ClosedRange<Double> = 1.0...3.0
    static let step: Double = 0.25
    static let defaultValue: Double = 1.0

    /// NaN/infinite -> default; clamps to range; rounds to the nearest step (ties up).
    static func sanitized(_ raw: Double) -> Double {
        guard raw.isFinite else { return defaultValue }
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        let snapped = (clamped / step).rounded(.toNearestOrAwayFromZero) * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    /// Largest allowed step <= `requested` whose panel fits into `visible` minus 2 * margin; never below 1.0.
    static func effective(requested: Double, fitting visible: CGSize) -> Double {
        var scale = sanitized(requested)
        let margin = CompactPanelPlacement.margin
        while scale > range.lowerBound {
            let size = CompactMetrics(scale: scale).panelSize
            if size.width + 2 * margin <= visible.width && size.height + 2 * margin <= visible.height {
                return scale
            }
            scale -= step
        }
        return range.lowerBound
    }
}

nonisolated struct CompactMetrics: Equatable {
    let scale: Double

    init(scale: Double) {
        self.scale = CompactScale.sanitized(scale)
    }

    private var k: CGFloat { CGFloat(scale) }

    var panelSize: CGSize { CGSize(width: 168 * k, height: 56 * k) }
    var cornerRadius: CGFloat { panelSize.height / 2 }
    var leadingInset: CGFloat { 6 * k }
    var trailingInset: CGFloat { 8 * k }
    var gapAfterButton: CGFloat { 10 * k }
    var gapBeforeExpand: CGFloat { 8 * k }
    var recordHit: CGFloat { 44 * k }
    var recordDisc: CGFloat { 40 * k }
    var ringStroke: CGFloat { 2.5 * k }
    var dotGlyph: CGFloat { 18 * k }
    var stopGlyph: CGFloat { 16 * k }
    var stopGlyphCorner: CGFloat { 4 * k }
    var indicatorWidth: CGFloat { 64 * k }
    var stateDot: CGFloat { 6 * k }
    var timerFontSize: CGFloat { 15 * k }
    var captionFontSize: CGFloat { 11 * k }
    var warningSymbolSize: CGFloat { 11 * k }
    var barWidth: CGFloat { 3 * k }
    var barGap: CGFloat { 2 * k }
    var barMaxHeight: CGFloat { 10 * k }
    var expandHit: CGFloat { 28 * k }
    var expandSymbolSize: CGFloat { 12 * k }
    var pulseSpread: CGFloat { 0.18 * recordDisc }

    /// Rounds a length to the device pixel grid.
    static func snapped(_ value: CGFloat, backingScale: CGFloat) -> CGFloat {
        guard backingScale > 0 else { return value }
        return (value * backingScale).rounded() / backingScale
    }

    /// Horizontal layout on the pixel grid: the panel width is snapped and the indicator column takes the
    /// remainder, so the parts always add up to the snapped width (hit targets are snapped up-safe).
    struct SnappedRow: Equatable {
        var panelWidth, leadingInset, recordHit, gapAfterButton, indicatorWidth, gapBeforeExpand, expandHit,
            trailingInset: CGFloat
    }

    func snappedRow(backingScale: CGFloat) -> SnappedRow {
        func s(_ v: CGFloat) -> CGFloat { Self.snapped(v, backingScale: backingScale) }
        let width = s(panelSize.width)
        let lead = s(leadingInset), rec = s(recordHit), gap1 = s(gapAfterButton)
        let gap2 = s(gapBeforeExpand), exp = s(expandHit), trail = s(trailingInset)
        let indicator = width - (lead + rec + gap1 + gap2 + exp + trail)
        return SnappedRow(panelWidth: width, leadingInset: lead, recordHit: rec, gapAfterButton: gap1,
                          indicatorWidth: indicator, gapBeforeExpand: gap2, expandHit: exp, trailingInset: trail)
    }
}
