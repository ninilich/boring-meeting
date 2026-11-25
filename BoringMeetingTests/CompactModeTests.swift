import XCTest
import CoreGraphics
@testable import BoringMeeting

final class CompactModeTests: XCTestCase {

    // MARK: T1 reducer table

    private func check(_ mode: CompactMode, _ event: CompactEvent,
                       to expectedMode: CompactMode, panel: Bool?, window: MainWindowAction,
                       file: StaticString = #filePath, line: UInt = #line) {
        let r = CompactMode.next(mode, event)
        XCTAssertEqual(r.mode, expectedMode, file: file, line: line)
        XCTAssertEqual(r.effects, CompactEffects(panelVisible: panel, mainWindow: window), file: file, line: line)
    }

    func testFullEnter() { check(.full, .enterRequested, to: .compact, panel: true, window: .hide) }
    func testCompactEnter() { check(.compact, .enterRequested, to: .compact, panel: true, window: .none) }
    func testCompactExit() { check(.compact, .exitRequested, to: .full, panel: false, window: .show) }
    func testFullExit() { check(.full, .exitRequested, to: .full, panel: nil, window: .show) }
    func testCompactWindowBecameVisible() { check(.compact, .mainWindowBecameVisible, to: .full, panel: false, window: .none) }
    func testFullWindowBecameVisible() { check(.full, .mainWindowBecameVisible, to: .full, panel: nil, window: .none) }

    func testNoneEffectsConstant() {
        XCTAssertEqual(CompactEffects.none, CompactEffects(panelVisible: nil, mainWindow: .none))
    }

    // MARK: T2 idempotence / repeated calls

    func testEnterTwiceIsStable() {
        let first = CompactMode.next(.full, .enterRequested)
        let second = CompactMode.next(first.mode, .enterRequested)
        XCTAssertEqual(second.mode, .compact)
        XCTAssertEqual(second.effects.panelVisible, true)
        XCTAssertEqual(second.effects.mainWindow, .none, "second enter must not hide the window again")
    }

    func testExitTwiceIsStable() {
        let first = CompactMode.next(.compact, .exitRequested)
        let second = CompactMode.next(first.mode, .exitRequested)
        XCTAssertEqual(second.mode, .full)
        XCTAssertNotEqual(second.effects.panelVisible, true)
    }

    func testWindowBecameVisibleInFullRepeated() {
        var mode = CompactMode.full
        for _ in 0..<5 {
            let r = CompactMode.next(mode, .mainWindowBecameVisible)
            XCTAssertEqual(r.effects, .none)
            mode = r.mode
        }
        XCTAssertEqual(mode, .full)
    }

    func testRapidToggleKeepsASurfaceVisible() {
        var mode = CompactMode.full
        var windowVisible = true
        var panelVisible = false
        let events: [CompactEvent] = [.enterRequested, .exitRequested, .enterRequested, .enterRequested,
                                      .mainWindowBecameVisible, .exitRequested, .exitRequested, .enterRequested,
                                      .enterRequested, .exitRequested]
        for e in events {
            let r = CompactMode.next(mode, e)
            mode = r.mode
            if let p = r.effects.panelVisible { panelVisible = p }
            switch r.effects.mainWindow {
            case .show: windowVisible = true
            case .hide: windowVisible = false
            case .none: break
            }
            // mainWindowBecameVisible means the window is on screen by another path
            if e == .mainWindowBecameVisible { windowVisible = true }
            XCTAssertTrue(windowVisible || panelVisible, "no surface visible after \(e)")
            if mode == .compact { XCTAssertTrue(panelVisible); XCTAssertFalse(windowVisible) }
            if mode == .full { XCTAssertFalse(panelVisible); XCTAssertTrue(windowVisible) }
        }
    }

    func testEveryPairIsTotal() {
        for m in [CompactMode.full, .compact] {
            for e in [CompactEvent.enterRequested, .exitRequested, .mainWindowBecameVisible] {
                let r = CompactMode.next(m, e)
                // never shows panel and window-hide in full result
                if r.mode == .full { XCTAssertNotEqual(r.effects.mainWindow, .hide) }
            }
        }
    }

    // MARK: T3 recorder state mapping

    private func state(_ p: RecordingPhase, _ t: TimeInterval = 0, _ msg: String? = nil) -> CompactRecorderState {
        CompactRecorderState(phase: p, elapsed: t, interruptedMessage: msg)
    }

    func testIdle() {
        let s = state(.idle)
        XCTAssertEqual(s, .idle)
        XCTAssertEqual(s.primaryAction, .start)
        XCTAssertTrue(s.isPrimaryEnabled)
        XCTAssertEqual(s.timerText, "0:00")
        XCTAssertEqual(s.statusCaption, "Ready")
        XCTAssertFalse(s.showsLevel)
        XCTAssertEqual(s.buttonAccessibilityLabel, "Start Recording")
    }

    func testIdleIgnoresElapsed() {
        XCTAssertEqual(state(.idle, 500), .idle)
        XCTAssertEqual(state(.idle, 500).timerText, "0:00")
    }

    func testStarting() {
        let s = state(.starting, 3)
        XCTAssertEqual(s, .starting)
        XCTAssertEqual(s.primaryAction, .stop)
        XCTAssertTrue(s.isPrimaryEnabled)
        XCTAssertEqual(s.timerText, "")
        XCTAssertEqual(s.statusCaption, "Starting")
        XCTAssertFalse(s.showsLevel)
    }

    func testStartingWinsOverInterruptedMessage() {
        XCTAssertEqual(state(.starting, 0, "x"), .starting)
    }

    func testRecording() {
        let s = state(.recording, 757)
        XCTAssertEqual(s, .recording(elapsed: "12:37"))
        XCTAssertEqual(s.primaryAction, .stop)
        XCTAssertTrue(s.isPrimaryEnabled)
        XCTAssertEqual(s.timerText, "12:37")
        XCTAssertEqual(s.statusCaption, "")
        XCTAssertTrue(s.showsLevel)
        XCTAssertEqual(s.buttonAccessibilityLabel, "Stop Recording")
        XCTAssertEqual(s.accessibilityLabel, "BoringMeeting, Recording, 12:37")
    }

    func testRecordingWinsOverInterruptedMessage() {
        XCTAssertEqual(state(.recording, 5, "x"), .recording(elapsed: "0:05"))
    }

    func testRecordingTimerFormats() {
        XCTAssertEqual(state(.recording, 0).timerText, "0:00")
        XCTAssertEqual(state(.recording, 9).timerText, "0:09")
        XCTAssertEqual(state(.recording, 59).timerText, "0:59")
        XCTAssertEqual(state(.recording, 60).timerText, "1:00")
        XCTAssertEqual(state(.recording, 3599).timerText, "59:59")
        XCTAssertEqual(state(.recording, 3600).timerText, "1:00:00")
        XCTAssertEqual(state(.recording, 3723).timerText, "1:02:03")
    }

    func testNegativeElapsedClampsToZero() {
        XCTAssertEqual(state(.recording, -5).timerText, "0:00")
        XCTAssertEqual(state(.recording, -.infinity).timerText, "0:00")
    }

    func testNonFiniteElapsedIsZero() {
        XCTAssertEqual(state(.recording, .nan).timerText, "0:00")
        XCTAssertEqual(state(.recording, .infinity).timerText, "0:00")
        XCTAssertEqual(state(.recording, -.infinity).timerText, "0:00")
    }

    func testFractionalElapsedTruncates() {
        XCTAssertEqual(state(.recording, 3599.9).timerText, "59:59")
    }

    func testHugeFiniteElapsedIsCapped() {
        XCTAssertEqual(state(.recording, 1e300).timerText, "99:59:59")
    }

    func testFinishing() {
        let s = state(.stopping, 100)
        XCTAssertEqual(s, .finishing)
        XCTAssertEqual(s.primaryAction, CompactPrimaryAction.none)
        XCTAssertFalse(s.isPrimaryEnabled)
        XCTAssertEqual(s.statusCaption, "Finishing")
        XCTAssertFalse(s.showsLevel)
        XCTAssertEqual(s.buttonAccessibilityLabel, "Finishing Recording")
    }

    func testStoppingWinsOverInterruptedMessage() {
        XCTAssertEqual(state(.stopping, 0, "x"), .finishing)
    }

    func testInterrupted() {
        let s = state(.idle, 0, "Mic lost")
        XCTAssertEqual(s, .interrupted(message: "Mic lost"))
        XCTAssertEqual(s.primaryAction, .start)
        XCTAssertTrue(s.isPrimaryEnabled)
        XCTAssertEqual(s.timerText, "")
        XCTAssertEqual(s.statusCaption, "Stopped")
        XCTAssertFalse(s.showsLevel)
        XCTAssertEqual(s.buttonAccessibilityLabel, "Start Recording")
    }

    func testEmptyInterruptedMessageIsStillInterrupted() {
        // non-nil means interrupted, even if empty
        XCTAssertEqual(state(.idle, 0, ""), .interrupted(message: ""))
    }

    func testAccessibilityLabelsNonEmptyForAllStates() {
        let all = [state(.idle), state(.starting), state(.recording, 1), state(.stopping), state(.idle, 0, "m")]
        for s in all {
            XCTAssertFalse(s.accessibilityLabel.isEmpty)
            XCTAssertFalse(s.buttonAccessibilityLabel.isEmpty)
        }
    }

    func testAccessibilityValueEveryState() {
        XCTAssertEqual(state(.idle).accessibilityValue, "Ready")
        XCTAssertEqual(state(.starting).accessibilityValue, "Starting")
        XCTAssertEqual(state(.recording, 757).accessibilityValue, "Recording, 12:37")
        XCTAssertEqual(state(.recording, 3723).accessibilityValue, "Recording, 1:02:03")
        XCTAssertEqual(state(.stopping).accessibilityValue, "Finishing recording")
        XCTAssertEqual(state(.idle, 0, "Mic lost").accessibilityValue, "Stopped")
    }

    func testAccessibilityValueNeverLeaksInterruptedMessage() {
        let msg = "Secret device message 42"
        XCTAssertFalse(state(.idle, 0, msg).accessibilityValue.contains(msg))
        XCTAssertFalse(state(.idle, 0, msg).accessibilityValue.contains("42"))
    }

    func testMappingIsDeterministic() {
        XCTAssertEqual(state(.recording, 42), state(.recording, 42))
    }

    // MARK: T4 PanelDrag

    func testThresholdConstant() { XCTAssertEqual(PanelDrag.threshold, 3) }

    func testMovedNilInputs() {
        XCTAssertFalse(PanelDrag.moved(nil, nil))
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 1, y: 1), nil))
        XCTAssertFalse(PanelDrag.moved(nil, CGPoint(x: 100, y: 100)))
    }

    func testMovedSamePoint() {
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 5)))
    }

    func testMovedExactlyThresholdIsNotMoved() {
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 13, y: 10)))
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 13)))
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 7, y: 10)))
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 7)))
    }

    func testMovedJustOverThresholdEitherAxis() {
        XCTAssertTrue(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 13.1, y: 10)))
        XCTAssertTrue(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 13.1)))
    }

    func testMovedNegativeDeltas() {
        XCTAssertTrue(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 6.9, y: 10)))
        XCTAssertTrue(PanelDrag.moved(CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 6.9)))
        XCTAssertTrue(PanelDrag.moved(CGPoint(x: 0, y: 0), CGPoint(x: -100, y: -100)))
    }

    func testMovedIsSymmetric() {
        let a = CGPoint(x: 0, y: 0), b = CGPoint(x: 5, y: 0)
        XCTAssertEqual(PanelDrag.moved(a, b), PanelDrag.moved(b, a))
    }

    func testMovedHugeAndNonFinite() {
        XCTAssertTrue(PanelDrag.moved(CGPoint(x: 0, y: 0), CGPoint(x: 1e9, y: 1e9)))
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 0, y: 0)))
        XCTAssertFalse(PanelDrag.moved(CGPoint(x: 0, y: 0), CGPoint(x: CGFloat.nan, y: CGFloat.nan)))
    }

    // MARK: T5 LevelMeter

    func testNormalizedBasics() {
        XCTAssertEqual(LevelMeter.normalized(0), 0)
        XCTAssertEqual(LevelMeter.normalized(1), 1)
        XCTAssertEqual(LevelMeter.normalized(0.5), 0.5, accuracy: 1e-6)
    }

    func testNormalizedAdversarial() {
        XCTAssertEqual(LevelMeter.normalized(.nan), 0)
        XCTAssertEqual(LevelMeter.normalized(-0.5), 0)
        XCTAssertEqual(LevelMeter.normalized(-.infinity), 0)
        XCTAssertEqual(LevelMeter.normalized(1.5), 1)
        XCTAssertEqual(LevelMeter.normalized(.infinity), 1)
        XCTAssertEqual(LevelMeter.normalized(Float.greatestFiniteMagnitude), 1)
    }

    func testLitBarsEndpoints() {
        XCTAssertEqual(LevelMeter.litBars(0, bars: 5), 0)
        XCTAssertEqual(LevelMeter.litBars(1, bars: 5), 5)
    }

    func testLitBarsBoundsAndMonotonic() {
        var prev = 0
        for i in 0...100 {
            let n = Double(i) / 100
            let lit = LevelMeter.litBars(n, bars: 5)
            XCTAssertTrue((0...5).contains(lit))
            XCTAssertGreaterThanOrEqual(lit, prev)
            prev = lit
        }
    }

    func testLitBarsOutOfRangeInputsStayInBounds() {
        for n in [-1.0, 2.0, 1e9, -.infinity, .infinity, .nan] {
            let lit = LevelMeter.litBars(n, bars: 5)
            XCTAssertTrue((0...5).contains(lit), "input \(n) gave \(lit)")
        }
    }

    func testLitBarsHugeBarCount() {
        for n in [0.0, 0.5, 1.0, 2.0, .nan] {
            let lit = LevelMeter.litBars(n, bars: Int.max)
            XCTAssertTrue((0...Int.max).contains(lit))
        }
        XCTAssertEqual(LevelMeter.litBars(0, bars: Int.max), 0)
    }

    func testLitBarsZeroBars() {
        XCTAssertEqual(LevelMeter.litBars(1, bars: 0), 0)
        XCTAssertEqual(LevelMeter.litBars(0.5, bars: 0), 0)
    }

    func testLitBarsPerceptualCurveIsNotBelowLinear() {
        // sqrt curve lifts quiet levels: 0.25 of 4 bars lights at least the linear 1 bar
        XCTAssertGreaterThanOrEqual(LevelMeter.litBars(0.25, bars: 4), 1)
    }
}
