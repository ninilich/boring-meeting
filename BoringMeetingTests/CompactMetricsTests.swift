import XCTest
import CoreGraphics
@testable import BoringMeeting

final class CompactMetricsTests: XCTestCase {

    private let steps: [Double] = stride(from: 1.0, through: 3.0, by: 0.25).map { $0 }
    private let margin = CompactPanelPlacement.margin

    // MARK: T8 CompactScale.sanitized

    func testScaleConstants() {
        XCTAssertEqual(CompactScale.range, 1.0...3.0)
        XCTAssertEqual(CompactScale.step, 0.25)
        XCTAssertEqual(CompactScale.defaultValue, 1.0)
        XCTAssertEqual(steps.count, 9)
    }

    func testSanitizedNonFinite() {
        XCTAssertEqual(CompactScale.sanitized(.nan), 1.0)
        XCTAssertEqual(CompactScale.sanitized(.infinity), 1.0)
        XCTAssertEqual(CompactScale.sanitized(-.infinity), 1.0)
    }

    func testSanitizedBelowRange() {
        XCTAssertEqual(CompactScale.sanitized(0), 1.0)
        XCTAssertEqual(CompactScale.sanitized(0.5), 1.0)
        XCTAssertEqual(CompactScale.sanitized(-3), 1.0)
        XCTAssertEqual(CompactScale.sanitized(Double.leastNonzeroMagnitude), 1.0)
    }

    func testSanitizedAboveRange() {
        XCTAssertEqual(CompactScale.sanitized(3.5), 3.0)
        XCTAssertEqual(CompactScale.sanitized(99), 3.0)
        XCTAssertEqual(CompactScale.sanitized(Double.greatestFiniteMagnitude), 3.0)
    }

    func testSanitizedRounding() {
        XCTAssertEqual(CompactScale.sanitized(1.3), 1.25)
        XCTAssertEqual(CompactScale.sanitized(1.375), 1.5, "ties round up")
        XCTAssertEqual(CompactScale.sanitized(1.12), 1.0)
        XCTAssertEqual(CompactScale.sanitized(2.9), 3.0)
        XCTAssertEqual(CompactScale.sanitized(1.125), 1.25, "tie rounds up")
        XCTAssertEqual(CompactScale.sanitized(1.1249), 1.0)
        XCTAssertEqual(CompactScale.sanitized(2.875), 3.0)
        XCTAssertEqual(CompactScale.sanitized(-0.0), 1.0)
    }

    func testSanitizedExactStepsUnchangedAndIdempotent() {
        for s in steps {
            XCTAssertEqual(CompactScale.sanitized(s), s)
            XCTAssertEqual(CompactScale.sanitized(CompactScale.sanitized(s + 0.07)), CompactScale.sanitized(s + 0.07))
        }
    }

    // MARK: T9 metrics table

    func testMetricsTable() {
        for s in [1.0, 1.25, 1.5, 2.0, 3.0] {
            let m = CompactMetrics(scale: s)
            let k = CGFloat(s)
            XCTAssertEqual(m.scale, s)
            XCTAssertEqual(m.panelSize.width, 168 * k, accuracy: 1e-9)
            XCTAssertEqual(m.panelSize.height, 56 * k, accuracy: 1e-9)
            XCTAssertEqual(m.recordHit, 44 * k, accuracy: 1e-9)
            XCTAssertEqual(m.recordDisc, 40 * k, accuracy: 1e-9)
            XCTAssertEqual(m.expandHit, 28 * k, accuracy: 1e-9)
            XCTAssertEqual(m.timerFontSize, 15 * k, accuracy: 1e-9)
            XCTAssertEqual(m.captionFontSize, 11 * k, accuracy: 1e-9)
            XCTAssertEqual(m.ringStroke, 2.5 * k, accuracy: 1e-9)
            XCTAssertEqual(m.dotGlyph, 18 * k, accuracy: 1e-9)
            XCTAssertEqual(m.stopGlyph, 16 * k, accuracy: 1e-9)
            XCTAssertEqual(m.stopGlyphCorner, 4 * k, accuracy: 1e-9)
            XCTAssertEqual(m.indicatorWidth, 64 * k, accuracy: 1e-9)
            XCTAssertEqual(m.stateDot, 6 * k, accuracy: 1e-9)
            XCTAssertEqual(m.warningSymbolSize, 11 * k, accuracy: 1e-9)
            XCTAssertEqual(m.expandSymbolSize, 12 * k, accuracy: 1e-9)
            XCTAssertEqual(m.barWidth, 3 * k, accuracy: 1e-9)
            XCTAssertEqual(m.barGap, 2 * k, accuracy: 1e-9)
            XCTAssertEqual(m.barMaxHeight, 10 * k, accuracy: 1e-9)
            XCTAssertEqual(m.leadingInset, 6 * k, accuracy: 1e-9)
            XCTAssertEqual(m.gapAfterButton, 10 * k, accuracy: 1e-9)
            XCTAssertEqual(m.gapBeforeExpand, 8 * k, accuracy: 1e-9)
            XCTAssertEqual(m.trailingInset, 8 * k, accuracy: 1e-9)
            XCTAssertEqual(m.cornerRadius, m.panelSize.height / 2, accuracy: 1e-9)
            XCTAssertEqual(m.pulseSpread, 0.18 * m.recordDisc, accuracy: 1e-9)
        }
    }

    func testWidthsSumToPanelWidth() {
        for s in steps {
            let m = CompactMetrics(scale: s)
            let sum = m.leadingInset + m.recordHit + m.gapAfterButton + m.indicatorWidth
                + m.gapBeforeExpand + m.expandHit + m.trailingInset
            XCTAssertEqual(sum, m.panelSize.width, accuracy: 1e-9, "scale \(s)")
        }
    }

    func testInitSanitizes() {
        XCTAssertEqual(CompactMetrics(scale: .nan).scale, 1.0)
        XCTAssertEqual(CompactMetrics(scale: 99).scale, 3.0)
        XCTAssertEqual(CompactMetrics(scale: 0).panelSize, CGSize(width: 168, height: 56))
        XCTAssertEqual(CompactMetrics(scale: 1.3), CompactMetrics(scale: 1.25))
    }

    // MARK: T10 hit target invariants

    func testHitTargetInvariantsAtEveryStep() {
        for s in steps {
            let m = CompactMetrics(scale: s)
            XCTAssertGreaterThanOrEqual(m.recordHit, 44, "scale \(s)")
            XCTAssertGreaterThanOrEqual(m.expandHit, 28, "scale \(s)")
            XCTAssertGreaterThan(m.recordHit, m.expandHit)
            XCTAssertGreaterThan(m.expandHit, m.stateDot)
        }
    }

    func testHitTargetsAtEveryStepAfterSnapping() {
        for s in steps {
            let m = CompactMetrics(scale: s)
            for backing: CGFloat in [1, 2] {
                XCTAssertGreaterThanOrEqual(CompactMetrics.snapped(m.recordHit, backingScale: backing), 44)
                XCTAssertGreaterThanOrEqual(CompactMetrics.snapped(m.expandHit, backingScale: backing), 28)
            }
        }
    }

    func testSnappedLayoutPartsSumToSnappedPanelWidth() {
        for s in steps {
            let m = CompactMetrics(scale: s)
            for backing: CGFloat in [1, 2] {
                func sn(_ v: CGFloat) -> CGFloat { CompactMetrics.snapped(v, backingScale: backing) }
                let sum = sn(m.leadingInset) + sn(m.recordHit) + sn(m.gapAfterButton) + sn(m.indicatorWidth)
                    + sn(m.gapBeforeExpand) + sn(m.expandHit) + sn(m.trailingInset)
                XCTAssertEqual(sum, sn(m.panelSize.width), accuracy: 1 / backing + 1e-9,
                               "scale \(s) backing \(backing)")
                XCTAssertGreaterThanOrEqual(sn(m.recordHit), 44)
                XCTAssertGreaterThanOrEqual(sn(m.expandHit), 28)
            }
        }
    }

    // MARK: T11 snapped

    func testSnappedBacking1() {
        XCTAssertEqual(CompactMetrics.snapped(7.5, backingScale: 1), 8)
        XCTAssertEqual(CompactMetrics.snapped(7.3, backingScale: 1), 7)
        XCTAssertEqual(CompactMetrics.snapped(55, backingScale: 1), 55)
    }

    func testSnappedBacking2() {
        XCTAssertEqual(CompactMetrics.snapped(7.5, backingScale: 2), 7.5)
        XCTAssertEqual(CompactMetrics.snapped(7.3, backingScale: 2), 7.5)
        XCTAssertEqual(CompactMetrics.snapped(7.1, backingScale: 2), 7.0)
    }

    func testSnappedIdempotentAndZero() {
        for backing: CGFloat in [1, 2, 3] {
            for v: CGFloat in [0, 0.3, 7.3, 55.55, 504] {
                let once = CompactMetrics.snapped(v, backingScale: backing)
                XCTAssertEqual(CompactMetrics.snapped(once, backingScale: backing), once)
            }
        }
        XCTAssertEqual(CompactMetrics.snapped(0, backingScale: 2), 0)
    }

    // MARK: T12 effective

    func testEffectiveFitsLargeScreen() {
        XCTAssertEqual(CompactScale.effective(requested: 3.0, fitting: CGSize(width: 1440, height: 900)), 3.0)
    }

    func testEffectiveShrinksOnSmallScreen() {
        XCTAssertEqual(CompactScale.effective(requested: 3.0, fitting: CGSize(width: 400, height: 150)), 2.0)
    }

    func testEffectiveNeverBelowOne() {
        XCTAssertEqual(CompactScale.effective(requested: 3.0, fitting: CGSize(width: 100, height: 40)), 1.0)
        XCTAssertEqual(CompactScale.effective(requested: 2.0, fitting: .zero), 1.0)
    }

    func testEffectiveAlwaysOnStepAndNotAboveRequested() {
        let sizes = [CGSize(width: 200, height: 80), CGSize(width: 400, height: 150), CGSize(width: 600, height: 200),
                     CGSize(width: 1440, height: 900), CGSize(width: 3000, height: 100), CGSize(width: 100, height: 3000)]
        for size in sizes {
            for req in steps {
                let e = CompactScale.effective(requested: req, fitting: size)
                XCTAssertLessThanOrEqual(e, req)
                XCTAssertGreaterThanOrEqual(e, 1.0)
                XCTAssertTrue(steps.contains(e), "\(e) not a step")
                if e > 1.0 {
                    let m = CompactMetrics(scale: e)
                    XCTAssertLessThanOrEqual(m.panelSize.width + 2 * margin, size.width)
                    XCTAssertLessThanOrEqual(m.panelSize.height + 2 * margin, size.height)
                }
            }
        }
    }

    func testEffectiveIsLargestFittingStep() {
        // 3.0 -> 504x168; with margin 528x192. Exactly fitting screen keeps 3.0.
        XCTAssertEqual(CompactScale.effective(requested: 3.0, fitting: CGSize(width: 528, height: 192)), 3.0)
        XCTAssertEqual(CompactScale.effective(requested: 3.0, fitting: CGSize(width: 527, height: 192)), 2.75)
    }

    // MARK: T13 defaultFrame

    func testMarginConstant() { XCTAssertEqual(CompactPanelPlacement.margin, 12) }

    func testDefaultFrameTopRight() {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        for s in [1.0, 3.0] {
            let size = CompactMetrics(scale: s).panelSize
            let f = CompactPanelPlacement.defaultFrame(size: size, in: visible)
            XCTAssertEqual(f.size, size)
            XCTAssertEqual(f.maxX, visible.maxX - 12, accuracy: 1e-9)
            XCTAssertEqual(f.maxY, visible.maxY - 12, accuracy: 1e-9)
        }
    }

    func testDefaultFrameOnNegativeOriginScreen() {
        let visible = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let f = CompactPanelPlacement.defaultFrame(size: CGSize(width: 168, height: 56), in: visible)
        XCTAssertEqual(f.maxX, -12, accuracy: 1e-9)
        XCTAssertEqual(f.maxY, 868, accuracy: 1e-9)
    }

    func testDefaultFrameScreenSmallerThanPanel() {
        let visible = CGRect(x: 10, y: 20, width: 100, height: 40)
        let size = CGSize(width: 504, height: 168)
        let f = CompactPanelPlacement.defaultFrame(size: size, in: visible)
        XCTAssertEqual(f.size, size)
        XCTAssertEqual(f.origin.x, visible.minX)
        XCTAssertEqual(f.origin.y, visible.minY)
    }

    func testClampedOversizeFramePinnedToMinEdge() {
        let visible = CGRect(x: 10, y: 20, width: 100, height: 40)
        let f = CGRect(x: 300, y: 300, width: 504, height: 168)
        let r = CompactPanelPlacement.clamped(f, visibleFrames: [visible])
        XCTAssertEqual(r.size, f.size)
        XCTAssertEqual(r.origin.x, visible.minX)
        XCTAssertEqual(r.origin.y, visible.minY)
    }

    // MARK: T14 clamped

    private let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private let left = CGRect(x: -1920, y: -100, width: 1920, height: 1080)

    func testClampedEmptyListReturnsInput() {
        let f = CGRect(x: -5000, y: 9000, width: 168, height: 56)
        XCTAssertEqual(CompactPanelPlacement.clamped(f, visibleFrames: []), f)
    }

    func testClampedInsideUnchangedAtEveryScale() {
        for s in [1.0, 2.0, 3.0] {
            let size = CompactMetrics(scale: s).panelSize
            let f = CGRect(origin: CGPoint(x: 300, y: 300), size: size)
            XCTAssertEqual(CompactPanelPlacement.clamped(f, visibleFrames: [main]), f)
        }
    }

    func testClampedPulledInFromEveryEdge() {
        for s in [1.0, 2.0, 3.0] {
            let size = CompactMetrics(scale: s).panelSize
            let origins = [CGPoint(x: 1400, y: 300), CGPoint(x: -50, y: 300),
                           CGPoint(x: 300, y: 860), CGPoint(x: 300, y: -30),
                           CGPoint(x: 1430, y: 870)]
            for o in origins {
                let r = CompactPanelPlacement.clamped(CGRect(origin: o, size: size), visibleFrames: [main])
                XCTAssertEqual(r.size, size)
                XCTAssertTrue(main.contains(r), "scale \(s) origin \(o) -> \(r)")
            }
        }
    }

    func testClampedKeepsPositionOnUntouchedAxis() {
        let size = CGSize(width: 168, height: 56)
        let r = CompactPanelPlacement.clamped(CGRect(origin: CGPoint(x: 1400, y: 300), size: size), visibleFrames: [main])
        XCTAssertEqual(r.origin.y, 300, accuracy: 1e-9)
    }

    func testClampedRemovedScreenGoesToMainDefault() {
        let size = CGSize(width: 168, height: 56)
        let stray = CGRect(x: 5000, y: 5000, width: 168, height: 56)
        XCTAssertEqual(CompactPanelPlacement.clamped(stray, visibleFrames: [main]),
                       CompactPanelPlacement.defaultFrame(size: size, in: main))
        XCTAssertEqual(CompactPanelPlacement.clamped(stray, visibleFrames: [main, left]),
                       CompactPanelPlacement.defaultFrame(size: size, in: main))
    }

    func testClampedNegativeOriginSecondaryScreenKept() {
        let f = CGRect(x: -1000, y: 200, width: 168, height: 56)
        XCTAssertEqual(CompactPanelPlacement.clamped(f, visibleFrames: [main, left]), f)
    }

    func testClampedPulledInOnNegativeOriginScreen() {
        let f = CGRect(x: -1950, y: 200, width: 168, height: 56)
        let r = CompactPanelPlacement.clamped(f, visibleFrames: [main, left])
        XCTAssertTrue(left.contains(r), "\(r)")
    }

    func testClampedDockOnLeftAndRight() {
        // visible frame excludes a 80 pt dock on the left / right
        let dockLeft = CGRect(x: 80, y: 0, width: 1360, height: 875)
        let dockRight = CGRect(x: 0, y: 0, width: 1360, height: 875)
        let size = CGSize(width: 168, height: 56)
        let a = CompactPanelPlacement.clamped(CGRect(origin: CGPoint(x: 20, y: 300), size: size), visibleFrames: [dockLeft])
        XCTAssertEqual(a.origin.x, 80, accuracy: 1e-9)
        XCTAssertEqual(a.origin.y, 300, accuracy: 1e-9)
        XCTAssertTrue(dockLeft.contains(a))
        let b = CompactPanelPlacement.clamped(CGRect(origin: CGPoint(x: 1300, y: 300), size: size), visibleFrames: [dockRight])
        XCTAssertEqual(b.origin.x, 1360 - 168, accuracy: 1e-9)
        XCTAssertEqual(b.origin.y, 300, accuracy: 1e-9)
        XCTAssertTrue(dockRight.contains(b))
    }

    func testClampedIsIdempotent() {
        let f = CGRect(x: 1400, y: -30, width: 504, height: 168)
        let once = CompactPanelPlacement.clamped(f, visibleFrames: [main])
        XCTAssertEqual(CompactPanelPlacement.clamped(once, visibleFrames: [main]), once)
    }

    // MARK: T15 anchorCorner (AppKit coordinates: y grows upward)

    func testAnchorCornerQuadrants() {
        let v = CGRect(x: 0, y: 0, width: 1000, height: 800)
        func frame(cx: CGFloat, cy: CGFloat) -> CGRect { CGRect(x: cx - 50, y: cy - 20, width: 100, height: 40) }
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: frame(cx: 100, cy: 700), in: v), .topLeft)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: frame(cx: 900, cy: 700), in: v), .topRight)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: frame(cx: 100, cy: 100), in: v), .bottomLeft)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: frame(cx: 900, cy: 100), in: v), .bottomRight)
    }

    func testAnchorCornerTiesGoTopRight() {
        let v = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let center = CGRect(x: 450, y: 380, width: 100, height: 40)   // center (500, 400)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: center, in: v), .topRight)
        let xTie = CGRect(x: 450, y: 80, width: 100, height: 40)      // center (500, 100)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: xTie, in: v), .bottomRight)
        let yTie = CGRect(x: 50, y: 380, width: 100, height: 40)      // center (100, 400)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: yTie, in: v), .topLeft)
    }

    func testAnchorCornerOnNegativeOriginScreen() {
        let v = CGRect(x: -1920, y: -100, width: 1920, height: 1080)
        let f = CGRect(x: -1900, y: 900, width: 168, height: 56)
        XCTAssertEqual(CompactPanelPlacement.anchorCorner(of: f, in: v), .topLeft)
    }

    // MARK: T16 resized

    private func point(_ r: CGRect, _ c: CompactPanelPlacement.Corner) -> CGPoint {
        switch c {
        case .topLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .topRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.minY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.minY)
        }
    }

    func testResizedKeepsCornerGrowAndShrink() {
        let small = CompactMetrics(scale: 1.0).panelSize
        let big = CompactMetrics(scale: 3.0).panelSize
        let corners: [CompactPanelPlacement.Corner] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        for c in corners {
            let f = CGRect(x: 400, y: 300, width: small.width, height: small.height)
            let grown = CompactPanelPlacement.resized(f, to: big, keeping: c)
            XCTAssertEqual(grown.size, big)
            XCTAssertEqual(point(grown, c).x, point(f, c).x, accuracy: 1e-9)
            XCTAssertEqual(point(grown, c).y, point(f, c).y, accuracy: 1e-9)
            let back = CompactPanelPlacement.resized(grown, to: small, keeping: c)
            XCTAssertEqual(back.size, small)
            XCTAssertEqual(point(back, c).x, point(f, c).x, accuracy: 1e-9)
            XCTAssertEqual(point(back, c).y, point(f, c).y, accuracy: 1e-9)
        }
    }

    func testResizedSameSizeIsNoOp() {
        let f = CGRect(x: 10, y: 20, width: 168, height: 56)
        for c in [CompactPanelPlacement.Corner.topLeft, .topRight, .bottomLeft, .bottomRight] {
            XCTAssertEqual(CompactPanelPlacement.resized(f, to: f.size, keeping: c), f)
        }
    }

    func testTopRightGrowthStaysInsideAfterClamp() {
        let size1 = CompactMetrics(scale: 1.0).panelSize
        let size3 = CompactMetrics(scale: 3.0).panelSize
        let f = CompactPanelPlacement.defaultFrame(size: size1, in: main)
        let r = CompactPanelPlacement.clamped(
            CompactPanelPlacement.resized(f, to: size3, keeping: .topRight), visibleFrames: [main])
        XCTAssertEqual(r.size, size3)
        XCTAssertTrue(main.contains(r))
    }

    func testBottomLeftGrowthAtScreenEdgeStaysInsideAfterClamp() {
        let size1 = CompactMetrics(scale: 1.0).panelSize
        let size3 = CompactMetrics(scale: 3.0).panelSize
        let f = CGRect(x: 0, y: 0, width: size1.width, height: size1.height)
        let r = CompactPanelPlacement.clamped(
            CompactPanelPlacement.resized(f, to: size3, keeping: .bottomLeft), visibleFrames: [main])
        XCTAssertTrue(main.contains(r))
    }

    func testRepeatedScaleChangesStayInside() {
        var f = CompactPanelPlacement.defaultFrame(size: CompactMetrics(scale: 1).panelSize, in: main)
        for s in [3.0, 1.0, 2.0, 3.0, 1.25, 2.75, 1.0] {
            let corner = CompactPanelPlacement.anchorCorner(of: f, in: main)
            f = CompactPanelPlacement.clamped(
                CompactPanelPlacement.resized(f, to: CompactMetrics(scale: s).panelSize, keeping: corner),
                visibleFrames: [main])
            XCTAssertTrue(main.contains(f), "scale \(s): \(f)")
        }
    }
}
