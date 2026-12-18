import CoreGraphics

/// All frames are in AppKit screen coordinates (y grows upward).
nonisolated enum CompactPanelPlacement {
    static let margin: CGFloat = 12
    enum Corner: Equatable { case topLeft, topRight, bottomLeft, bottomRight }

    /// Top-right of `visible`, inset by `margin`; pinned to the min edges if the panel is larger.
    static func defaultFrame(size: CGSize, in visible: CGRect) -> CGRect {
        CGRect(x: max(visible.minX, visible.maxX - margin - size.width),
               y: max(visible.minY, visible.maxY - margin - size.height),
               width: size.width, height: size.height)
    }

    /// Pulls the frame fully inside the visible frame it overlaps most. A frame that overlaps no visible
    /// frame goes to the default position on `visibleFrames[0]` (the main screen). Empty list: unchanged.
    static func clamped(_ frame: CGRect, visibleFrames: [CGRect]) -> CGRect {
        guard let main = visibleFrames.first else { return frame }
        var best: CGRect?
        var bestArea: CGFloat = 0
        for visible in visibleFrames {
            let i = frame.intersection(visible)
            guard !i.isNull, i.width > 0, i.height > 0 else { continue }
            let area = i.width * i.height
            if area > bestArea { best = visible; bestArea = area }
        }
        guard let target = best else { return defaultFrame(size: frame.size, in: main) }
        var r = frame
        r.origin.x = max(min(r.origin.x, target.maxX - r.width), target.minX)
        r.origin.y = max(min(r.origin.y, target.maxY - r.height), target.minY)
        return r
    }

    /// Corner of `visible` nearest to the frame's center (quadrant test, ties -> top / right).
    static func anchorCorner(of frame: CGRect, in visible: CGRect) -> Corner {
        let left = frame.midX < visible.midX
        let bottom = frame.midY < visible.midY
        switch (left, bottom) {
        case (true, true): return .bottomLeft
        case (true, false): return .topLeft
        case (false, true): return .bottomRight
        case (false, false): return .topRight
        }
    }

    /// New frame of `size` that keeps the given corner of `frame` fixed.
    static func resized(_ frame: CGRect, to size: CGSize, keeping corner: Corner) -> CGRect {
        let x: CGFloat, y: CGFloat
        switch corner {
        case .topLeft: x = frame.minX; y = frame.maxY - size.height
        case .topRight: x = frame.maxX - size.width; y = frame.maxY - size.height
        case .bottomLeft: x = frame.minX; y = frame.minY
        case .bottomRight: x = frame.maxX - size.width; y = frame.minY
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

nonisolated enum PanelDrag {
    static let threshold: CGFloat = 3   // in points, not scaled

    /// True when the pointer moved more than `threshold` on either axis.
    static func moved(_ a: CGPoint?, _ b: CGPoint?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.x - b.x) > threshold || abs(a.y - b.y) > threshold
    }
}

nonisolated enum LevelMeter {
    /// NaN/negative -> 0, > 1 -> 1.
    static func normalized(_ level: Float) -> Double {
        guard !level.isNaN else { return 0 }
        return Double(min(max(level, 0), 1))
    }

    /// 0...bars on a perceptual (sqrt) curve, rounded to nearest.
    static func litBars(_ normalized: Double, bars: Int) -> Int {
        guard bars > 0, !normalized.isNaN else { return 0 }
        let n = min(max(normalized, 0), 1)
        let lit = min(max((n.squareRoot() * Double(bars)).rounded(), 0), Double(bars))
        return Int(exactly: lit) ?? bars
    }
}
