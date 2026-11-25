import XCTest
@testable import BoringMeeting

/// T4, T5 (spec 3.3, 3.4 invariants 2-4).
final class SurfaceStyleTests: XCTestCase {

    private let kinds: [SurfaceKind] = [.chromeBlock, .contentBlock, .banner, .readingPane, .codeChip]
    private let flags = [(false, false), (true, false), (false, true), (true, true)]

    private func r(_ k: SurfaceKind, rt: Bool = false, ic: Bool = false) -> SurfaceStyle {
        SurfaceStyle.resolve(k, reduceTransparency: rt, increaseContrast: ic)
    }

    // MARK: T4 table

    func testChromeBlock() {
        let n = r(.chromeBlock)
        XCTAssertEqual(n.fill, .token(.tint))
        XCTAssertTrue(n.translucent)
        XCTAssertEqual(n.borderPixels, 0)
        XCTAssertEqual(n.cornerRadius, 12)

        let rt = r(.chromeBlock, rt: true)
        XCTAssertEqual(rt.fill, .system(.windowBackground))
        XCTAssertFalse(rt.translucent)
        XCTAssertEqual(rt.borderPixels, 0)

        XCTAssertEqual(r(.chromeBlock, ic: true).borderPixels, 1)
    }

    func testContentBlock() {
        for (rt, ic) in flags {
            let s = r(.contentBlock, rt: rt, ic: ic)
            XCTAssertEqual(s.fill, .token(.cardFill))
            XCTAssertFalse(s.translucent)
            XCTAssertEqual(s.cornerRadius, 12)
            XCTAssertEqual(s.borderPixels, ic ? 1 : 0)
        }
    }

    func testBanner() {
        for (rt, ic) in flags {
            let s = r(.banner, rt: rt, ic: ic)
            XCTAssertEqual(s.fill, .token(.recordSoft))
            XCTAssertFalse(s.translucent)
            XCTAssertEqual(s.cornerRadius, 0)
            XCTAssertEqual(s.borderPixels, ic ? 1 : 0)
        }
    }

    func testReadingPane() {
        for (rt, ic) in flags {
            let s = r(.readingPane, rt: rt, ic: ic)
            XCTAssertEqual(s.fill, .system(.textBackground))
            XCTAssertFalse(s.translucent)
            XCTAssertEqual(s.cornerRadius, 8)
            XCTAssertEqual(s.borderPixels, ic ? 1 : 0)
        }
    }

    func testCodeChip() {
        for (rt, ic) in flags {
            let s = r(.codeChip, rt: rt, ic: ic)
            XCTAssertEqual(s.fill, .token(.chip))
            XCTAssertEqual(s.cornerRadius, 6)
            XCTAssertEqual(s.borderPixels, ic ? 1 : 0)
        }
    }

    // MARK: T5 invariants

    func testReadingPaneNeverTranslucent() {
        for (rt, ic) in flags { XCTAssertFalse(r(.readingPane, rt: rt, ic: ic).translucent) }
    }

    func testReduceTransparencyMeansNoTranslucentSurface() {
        for k in kinds {
            for ic in [false, true] { XCTAssertFalse(r(k, rt: true, ic: ic).translucent, "\(k)") }
        }
    }

    func testNoBorderInNormalContrastAndOnePixelWithIncreaseContrast() {
        for k in kinds {
            for rt in [false, true] {
                XCTAssertEqual(r(k, rt: rt, ic: false).borderPixels, 0, "\(k)")
                XCTAssertEqual(r(k, rt: rt, ic: true).borderPixels, 1, "\(k)")
            }
        }
    }

    func testResolveIsIdempotent() {
        for k in kinds { XCTAssertEqual(r(k), r(k)) }
    }
}
