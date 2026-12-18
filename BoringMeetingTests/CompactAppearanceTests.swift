import XCTest
@testable import BoringMeeting

final class CompactAppearanceTests: XCTestCase {

    private func resolve(_ s: CompactRecorderState, rm: Bool = false, rt: Bool = false, ic: Bool = false) -> CompactAppearance {
        CompactAppearance.resolve(s, reduceMotion: rm, reduceTransparency: rt, increaseContrast: ic)
    }

    private let all: [CompactRecorderState] = [.idle, .starting, .recording(elapsed: "12:37"), .finishing,
                                               .interrupted(message: "m")]

    // MARK: appearance table

    func testIdle() {
        for rm in [false, true] {
            let a = resolve(.idle, rm: rm)
            XCTAssertEqual(a.glyph, .recordDot)
            XCTAssertEqual(a.glyphTint, .record)
            XCTAssertEqual(a.ring, .plain)
            XCTAssertFalse(a.stateDotBlinks)
            XCTAssertFalse(a.showsWarningBadge)
            XCTAssertEqual(a.buttonOpacity, 1.0)
        }
    }

    func testStarting() {
        let on = resolve(.starting)
        XCTAssertEqual(on.glyph, .recordDot)
        XCTAssertEqual(on.glyphTint, .record)
        XCTAssertEqual(on.ring, .spinner)
        XCTAssertFalse(on.stateDotBlinks)
        XCTAssertFalse(on.showsWarningBadge)
        XCTAssertEqual(on.buttonOpacity, 1.0)
        XCTAssertEqual(resolve(.starting, rm: true).ring, .staticDashed)
    }

    func testRecording() {
        let s = CompactRecorderState.recording(elapsed: "12:37")
        let on = resolve(s)
        XCTAssertEqual(on.glyph, .stopSquare)
        XCTAssertEqual(on.glyphTint, .record)
        XCTAssertEqual(on.ring, .pulse)
        XCTAssertTrue(on.stateDotBlinks)
        XCTAssertFalse(on.showsWarningBadge)
        XCTAssertEqual(on.buttonOpacity, 1.0)
        let rm = resolve(s, rm: true)
        XCTAssertEqual(rm.glyph, .stopSquare)
        XCTAssertEqual(rm.ring, .plain)
        XCTAssertFalse(rm.stateDotBlinks)
    }

    func testFinishing() {
        let on = resolve(.finishing)
        XCTAssertEqual(on.glyph, .stopSquare)
        XCTAssertEqual(on.glyphTint, .neutral)
        XCTAssertEqual(on.ring, .spinner)
        XCTAssertFalse(on.stateDotBlinks)
        XCTAssertFalse(on.showsWarningBadge)
        XCTAssertEqual(on.buttonOpacity, 0.55)
        XCTAssertEqual(resolve(.finishing, rm: true).ring, .staticDashed)
    }

    func testInterrupted() {
        for rm in [false, true] {
            let a = resolve(.interrupted(message: "m"), rm: rm)
            XCTAssertEqual(a.glyph, .recordDot)
            XCTAssertEqual(a.glyphTint, .record)
            XCTAssertEqual(a.ring, .plain)
            XCTAssertFalse(a.stateDotBlinks)
            XCTAssertTrue(a.showsWarningBadge)
            XCTAssertEqual(a.buttonOpacity, 1.0)
        }
    }

    func testReduceMotionNeverBlinksOrPulsesOrSpins() {
        for s in all {
            let a = resolve(s, rm: true)
            XCTAssertFalse(a.stateDotBlinks)
            XCTAssertNotEqual(a.ring, .pulse)
            XCTAssertNotEqual(a.ring, .spinner)
        }
    }

    // MARK: independent accessibility flags

    func testDefaultsMaterialAndOnePixelBorder() {
        for s in all {
            let a = resolve(s)
            XCTAssertTrue(a.usesMaterial)
            XCTAssertEqual(a.borderPixels, 1)
        }
    }

    func testReduceTransparencyOnlyChangesMaterial() {
        for s in all {
            for rm in [false, true] {
                var base = resolve(s, rm: rm)
                let rt = resolve(s, rm: rm, rt: true)
                XCTAssertFalse(rt.usesMaterial)
                base.usesMaterial = false
                XCTAssertEqual(rt, base)
            }
        }
    }

    func testIncreaseContrastOnlyChangesBorder() {
        for s in all {
            for rm in [false, true] {
                var base = resolve(s, rm: rm)
                let ic = resolve(s, rm: rm, ic: true)
                XCTAssertEqual(ic.borderPixels, 2)
                base.borderPixels = 2
                XCTAssertEqual(ic, base)
            }
        }
    }

    func testAllFlagsTogether() {
        for s in all {
            let a = resolve(s, rm: true, rt: true, ic: true)
            XCTAssertFalse(a.usesMaterial)
            XCTAssertEqual(a.borderPixels, 2)
        }
    }

    func testResolveIsRepeatable() {
        for s in all { XCTAssertEqual(resolve(s), resolve(s)) }
    }
}
