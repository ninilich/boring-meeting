import XCTest
@testable import BoringMeeting

/// Start/stop button layout: surface and warning per state, width math, opacity and flat fill.
final class StartStopButtonLayoutTests: XCTestCase {

    private func resolve(_ s: CompactRecorderState, w: CGFloat = 270, dark: Bool = false,
                         rt: Bool = false, ic: Bool = false) -> RecordControlLayout {
        RecordControlLayout.resolve(state: s, controlWidth: w, isDark: dark,
                                    reduceTransparency: rt, increaseContrast: ic)
    }

    private let recording = CompactRecorderState.recording(elapsed: "12:37")
    private let all: [CompactRecorderState] = [.idle, .starting, .recording(elapsed: "12:37"), .finishing,
                                               .interrupted(message: "Microphone changed")]

    // MARK: surface and warning per state

    func testSurfacePerState() {
        XCTAssertEqual(resolve(.idle).surface, .start)
        XCTAssertEqual(resolve(.starting).surface, .start)
        XCTAssertEqual(resolve(.interrupted(message: "x")).surface, .start)
        XCTAssertEqual(resolve(recording).surface, .stop)
        XCTAssertEqual(resolve(.finishing).surface, .neutral)
    }

    func testWarningOnlyWhileRecording() {
        for s in all {
            let l = resolve(s)
            if s == recording {
                XCTAssertNotEqual(l.warning, WarningPlacement.none)
            } else {
                XCTAssertEqual(l.warning, WarningPlacement.none, "\(s)")
                XCTAssertEqual(l.buttonWidth, 270, "full width without warning: \(s)")
            }
        }
    }

    func testHeightAlways72() {
        for s in all {
            for w in [CGFloat(100), 249, 250, 270, 380, 500, 2000] {
                XCTAssertEqual(resolve(s, w: w).height, 72, "\(s) \(w)")
            }
        }
    }

    func testSurfaceIndependentOfWidthAndFlags() {
        for s in all {
            let base = resolve(s).surface
            XCTAssertEqual(resolve(s, w: 500, dark: true, rt: true, ic: true).surface, base)
        }
    }

    // MARK: width math

    func testNarrowSidebar() {
        let l = resolve(recording, w: 270)
        XCTAssertEqual(l.warning, .column(width: 97))
        XCTAssertEqual(l.buttonWidth, 165)
    }

    func testWideSidebar() {
        let l = resolve(recording, w: 380)
        XCTAssertEqual(l.warning, .column(width: 137))
        XCTAssertEqual(l.buttonWidth, 235)
    }

    func testColumnClampedToMaximum() {
        let l = resolve(recording, w: 500)
        XCTAssertEqual(l.warning, .column(width: 140))
        XCTAssertEqual(l.buttonWidth, 352)
        XCTAssertEqual(resolve(recording, w: 2000).warning, .column(width: 140))
    }

    func testColumnClampedToMinimumAtThreshold() {
        // 250 x 0.36 = 90 -> clamped to 92; W = 250 is not below the fallback threshold.
        let l = resolve(recording, w: 250)
        XCTAssertEqual(l.warning, .column(width: 92))
        XCTAssertEqual(l.buttonWidth, 150)
    }

    func testFallbackBelow250() {
        XCTAssertEqual(resolve(recording, w: 249.9).warning, .iconColumn)
        XCTAssertEqual(resolve(recording, w: 100).warning, .iconColumn)
        XCTAssertEqual(resolve(recording, w: 0).warning, .iconColumn)
        XCTAssertEqual(resolve(recording, w: -10).warning, .iconColumn)
    }

    func testButtonPlusGapPlusColumnEqualsControlWidth() {
        for w in stride(from: CGFloat(250), through: 600, by: 1) {
            let l = resolve(recording, w: w)
            guard case let .column(cw) = l.warning else { return XCTFail("column expected at \(w)") }
            XCTAssertGreaterThanOrEqual(cw, 92)
            XCTAssertLessThanOrEqual(cw, 140)
            XCTAssertEqual(l.buttonWidth + 8 + cw, w, accuracy: 0.001, "w=\(w)")
        }
    }

    func testOtherStatesFullWidthEvenWhenNarrow() {
        for s in all where s != recording {
            XCTAssertEqual(resolve(s, w: 200).warning, WarningPlacement.none)
            XCTAssertEqual(resolve(s, w: 380).buttonWidth, 380)
        }
    }

    func testInterruptedUsesFullWidth() {
        let l = resolve(.interrupted(message: "Microphone changed"), w: 270)
        XCTAssertEqual(l.surface, .start)
        XCTAssertEqual(l.warning, WarningPlacement.none)
        XCTAssertEqual(l.buttonWidth, 270)
    }

    // MARK: opacity and flat fill

    func testFillOpacity() {
        for s in all {
            XCTAssertEqual(resolve(s, dark: false).fillOpacity, 0.94, accuracy: 0.0001)
            XCTAssertEqual(resolve(s, dark: true).fillOpacity, 0.92, accuracy: 0.0001)
            XCTAssertEqual(resolve(s, dark: false, rt: true).fillOpacity, 1.0)
            XCTAssertEqual(resolve(s, dark: true, rt: true).fillOpacity, 1.0)
        }
    }

    func testFlatFillIffIncreaseContrast() {
        for s in all {
            for dark in [false, true] {
                XCTAssertFalse(resolve(s, dark: dark, ic: false).flatFill)
                XCTAssertTrue(resolve(s, dark: dark, ic: true).flatFill)
            }
        }
    }

    func testReduceTransparencyKeepsLayoutAndSurface() {
        for s in all {
            let a = resolve(s), b = resolve(s, rt: true)
            XCTAssertEqual(a.surface, b.surface)
            XCTAssertEqual(a.buttonWidth, b.buttonWidth)
            XCTAssertEqual(a.warning, b.warning)
            XCTAssertEqual(a.height, b.height)
        }
    }

    func testResolveIsIdempotent() {
        XCTAssertEqual(resolve(recording, w: 333, dark: true), resolve(recording, w: 333, dark: true))
    }

    // MARK: Reviewer gaps

    func testFallbackThresholdBoundary() {
        XCTAssertEqual(resolve(recording, w: 249.5).warning, .iconColumn)
        XCTAssertEqual(resolve(recording, w: 250.0).warning, .column(width: 92))
        XCTAssertEqual(resolve(recording, w: 250.5).warning, .column(width: 92))
        XCTAssertEqual(resolve(recording, w: 251).warning, .column(width: 92))
    }

    func testFractionalWidths() {
        let a = resolve(recording, w: 277.78)   // 100.0008 -> 100
        XCTAssertEqual(a.warning, .column(width: 100))
        XCTAssertEqual(a.buttonWidth, 169.78, accuracy: 0.001)
        let b = resolve(recording, w: 270.4)    // 97.344 -> 97
        XCTAssertEqual(b.warning, .column(width: 97))
        XCTAssertEqual(b.buttonWidth, 165.4, accuracy: 0.001)
    }

    func testUnclampedIntermediateColumns() {
        let a = resolve(recording, w: 300)
        XCTAssertEqual(a.warning, .column(width: 108))
        XCTAssertEqual(a.buttonWidth, 184)
        let b = resolve(recording, w: 350)
        XCTAssertEqual(b.warning, .column(width: 126))
        XCTAssertEqual(b.buttonWidth, 216)
    }

    func testNonFiniteWidthTreatedAsZero() {
        for w in [CGFloat.nan, .infinity, -.infinity] {
            let l = resolve(recording, w: w)
            XCTAssertEqual(l.warning, .iconColumn, "w=\(w)")
            XCTAssertEqual(l.height, 72, "w=\(w)")
        }
    }

    func testIconColumnButtonWidth() {
        XCTAssertEqual(resolve(recording, w: 200).buttonWidth, 164)
        XCTAssertEqual(resolve(recording, w: 20).buttonWidth, 0)
        XCTAssertEqual(resolve(recording, w: 0).buttonWidth, 0)
    }

    func testNegativeWidthNeverGivesNegativeButtonWidth() {
        for s in all {
            XCTAssertGreaterThanOrEqual(resolve(s, w: -10).buttonWidth, 0, "\(s)")
            XCTAssertGreaterThanOrEqual(resolve(s, w: -.infinity).buttonWidth, 0, "\(s)")
        }
    }
}
