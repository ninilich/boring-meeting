import XCTest
@testable import BoringMeeting

/// T1, T2, T3, T6, T12 (spec: main-window-restyle.md, sections 2.4, 2.7, 3.1, 3.2).
final class ThemePaletteTests: XCTestCase {

    private let eps = 0.5 / 255.0

    private func v(_ t: BMToken, _ s: BMScheme, ic: Bool = false) -> RGBA {
        BMPalette.value(t, scheme: s, increaseContrast: ic)
    }

    private func assertHex(_ c: RGBA, _ hex: UInt32, alpha: Double = 1.0,
                           _ msg: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let r = Double((hex >> 16) & 0xFF) / 255, g = Double((hex >> 8) & 0xFF) / 255, b = Double(hex & 0xFF) / 255
        XCTAssertEqual(c.r, r, accuracy: eps, "r \(msg)", file: file, line: line)
        XCTAssertEqual(c.g, g, accuracy: eps, "g \(msg)", file: file, line: line)
        XCTAssertEqual(c.b, b, accuracy: eps, "b \(msg)", file: file, line: line)
        XCTAssertEqual(c.a, alpha, accuracy: 0.005, "a \(msg)", file: file, line: line)
    }

    private func assertWhite(_ c: RGBA, _ a: Double, _ msg: String = "", line: UInt = #line) {
        assertHex(c, 0xFFFFFF, alpha: a, msg, line: line)
    }
    private func assertBlack(_ c: RGBA, _ a: Double, _ msg: String = "", line: UInt = #line) {
        assertHex(c, 0x000000, alpha: a, msg, line: line)
    }

    // MARK: T1 cm tokens (normal contrast)

    func testCompactTokensLight() {
        assertWhite(v(.buttonFill, .light), 0.92, "buttonFill")
        assertBlack(v(.ring, .light), 0.14, "ring")
        assertWhite(v(.tint, .light), 0.35, "tint")
        assertBlack(v(.hairline, .light), 0.12, "hairline")
        assertBlack(v(.chip, .light), 0.07, "chip")
        assertBlack(v(.chipHover, .light), 0.12, "chipHover")
        assertBlack(v(.cardFill, .light), 0.04, "cardFill")
        assertHex(v(.recordSoft, .light), 0xFF3B30, alpha: 0.10, "recordSoft")
    }

    func testCompactTokensDark() {
        assertHex(v(.buttonFill, .dark), 0x2C2C2E, alpha: 0.92, "buttonFill")
        assertWhite(v(.ring, .dark), 0.22, "ring")
        assertBlack(v(.tint, .dark), 0.25, "tint")
        assertWhite(v(.hairline, .dark), 0.18, "hairline")
        assertWhite(v(.chip, .dark), 0.12, "chip")
        assertWhite(v(.chipHover, .dark), 0.20, "chipHover")
        assertWhite(v(.cardFill, .dark), 0.06, "cardFill")
        assertHex(v(.recordSoft, .dark), 0xFF453A, alpha: 0.16, "recordSoft")
    }

    func testButtonGradientTokensMatchTable() {
        assertHex(v(.startTop, .light), 0xD4F2DE)
        assertHex(v(.startBottom, .light), 0xA4DFB9)
        assertHex(v(.stopTop, .light), 0xFAD9D6)
        assertHex(v(.stopBottom, .light), 0xF2B3AE)
        assertHex(v(.neutralTop, .light), 0xF2F2F4)
        assertHex(v(.neutralBottom, .light), 0xE3E3E6)
        assertWhite(v(.buttonHighlight, .light), 0.70)

        assertHex(v(.startTop, .dark), 0x2F5A40)
        assertHex(v(.startBottom, .dark), 0x244A33)
        assertHex(v(.stopTop, .dark), 0x5A2A25)
        assertHex(v(.stopBottom, .dark), 0x47201C)
        assertHex(v(.neutralTop, .dark), 0x3A3A3C)
        assertHex(v(.neutralBottom, .dark), 0x2C2C2E)
        assertWhite(v(.buttonHighlight, .dark), 0.10)
    }

    // MARK: T2 Increase Contrast overrides

    func testIncreaseContrastAlphaOverrides() {
        XCTAssertEqual(v(.cardFill, .light, ic: true).a, 0.08, accuracy: 0.005)
        XCTAssertEqual(v(.cardFill, .dark, ic: true).a, 0.12, accuracy: 0.005)
        XCTAssertEqual(v(.recordSoft, .light, ic: true).a, 0.18, accuracy: 0.005)
        XCTAssertEqual(v(.recordSoft, .dark, ic: true).a, 0.24, accuracy: 0.005)
        // ring (label 60%) and hairline (label 50%): only the alpha is pinned, label RGB is not specified as RGBA.
        for s in [BMScheme.light, .dark] {
            XCTAssertEqual(v(.ring, s, ic: true).a, 0.60, accuracy: 0.005)
            XCTAssertEqual(v(.hairline, s, ic: true).a, 0.50, accuracy: 0.005)
        }
    }

    func testIncreaseContrastLeavesOtherTokensUnchanged() {
        let unchanged: [BMToken] = [.buttonFill, .tint, .chip, .chipHover, .readySoftOpaque]
        for t in unchanged {
            for s in [BMScheme.light, .dark] {
                XCTAssertEqual(v(t, s, ic: true), v(t, s, ic: false), "\(t) \(s)")
            }
        }
    }

    // MARK: Section 2.8 new tokens (Start button emphasis)

    func testButtonEmphasisTokensLight() {
        assertHex(v(.startBorder, .light), 0x248A3D, alpha: 0.70, "startBorder")
        assertHex(v(.stopBorder, .light), 0xFF3B30, alpha: 0.60, "stopBorder")
        assertHex(v(.startGlow, .light), 0x248A3D, alpha: 0.20, "startGlow")
        assertHex(v(.stopGlow, .light), 0xFF3B30, alpha: 0.18, "stopGlow")
        assertHex(v(.readyRing, .light), 0x34C759, alpha: 0.85, "readyRing")
    }

    func testButtonEmphasisTokensDark() {
        assertHex(v(.startBorder, .dark), 0x30D158, alpha: 0.60, "startBorder")
        assertHex(v(.stopBorder, .dark), 0xFF453A, alpha: 0.55, "stopBorder")
        assertHex(v(.startGlow, .dark), 0x30D158, alpha: 0.16, "startGlow")
        assertHex(v(.stopGlow, .dark), 0xFF453A, alpha: 0.14, "stopGlow")
        assertHex(v(.readyRing, .dark), 0x30D158, alpha: 0.85, "readyRing")
    }

    func testButtonEmphasisTokensIncreaseContrast() {
        for s in [BMScheme.light, .dark] {
            // borders: label 50%; only alpha pinned (label RGB is not specified as RGBA). 2 px width is view layer.
            XCTAssertEqual(v(.startBorder, s, ic: true).a, 0.50, accuracy: 0.005, "startBorder \(s)")
            XCTAssertEqual(v(.stopBorder, s, ic: true).a, 0.50, accuracy: 0.005, "stopBorder \(s)")
            // glows unchanged
            XCTAssertEqual(v(.startGlow, s, ic: true), v(.startGlow, s), "startGlow \(s)")
            XCTAssertEqual(v(.stopGlow, s, ic: true), v(.stopGlow, s), "stopGlow \(s)")
            // gradient fills unchanged at the palette layer
            for t in [BMToken.startTop, .startBottom, .stopTop, .stopBottom] {
                XCTAssertEqual(v(t, s, ic: true), v(t, s), "\(t) \(s)")
            }
        }
        assertHex(v(.readyRing, .light, ic: true), 0x34C759, alpha: 1.0, "readyRing light IC")
        assertHex(v(.readyRing, .dark, ic: true), 0x30D158, alpha: 1.0, "readyRing dark IC")
    }

    // MARK: T3 system roles

    func testSystemRolesNormalContrast() {
        let expected: [(BMRole, BMSystemColor)] = [
            (.record, .red), (.neutral, .gray), (.warning, .orange), (.success, .green),
            (.meterOff, .quaternaryLabel), (.text, .label), (.caption, .secondaryLabel),
            (.separator, .separator), (.readingSurface, .textBackground)]
        for (role, color) in expected {
            XCTAssertEqual(BMPalette.system(role, increaseContrast: false), color, "\(role)")
        }
    }

    func testSystemRolesIncreaseContrast() {
        XCTAssertEqual(BMPalette.system(.meterOff, increaseContrast: true), .tertiaryLabel)
        XCTAssertEqual(BMPalette.system(.caption, increaseContrast: true), .label)
        let same: [(BMRole, BMSystemColor)] = [
            (.record, .red), (.neutral, .gray), (.warning, .orange), (.success, .green),
            (.text, .label), (.separator, .separator), (.readingSurface, .textBackground)]
        for (role, color) in same {
            XCTAssertEqual(BMPalette.system(role, increaseContrast: true), color, "\(role)")
        }
    }

    func testSystemResolvesForEveryRole() {
        for role in BMRole.allCases {
            _ = BMPalette.system(role, increaseContrast: false)
            _ = BMPalette.system(role, increaseContrast: true)
        }
    }

    // MARK: T6 range

    func testAllComponentsWithinUnitRange() {
        for t in BMToken.allCases {
            for s in [BMScheme.light, .dark] {
                for ic in [false, true] {
                    let c = v(t, s, ic: ic)
                    for (n, x) in [("r", c.r), ("g", c.g), ("b", c.b), ("a", c.a)] {
                        XCTAssertTrue((0.0...1.0).contains(x), "\(t) \(s) ic=\(ic) \(n)=\(x)")
                    }
                }
            }
        }
    }

    func testRepeatedCallsAreDeterministic() {
        for t in BMToken.allCases {
            XCTAssertEqual(v(t, .light), v(t, .light))
            XCTAssertEqual(v(t, .dark, ic: true), v(t, .dark, ic: true))
        }
    }

    // MARK: T12 ready-green

    func testReadySoftTintValues() {
        assertHex(v(.readySoftTint, .light), 0xE1F5E7, alpha: 0.55)
        assertHex(v(.readySoftTint, .dark), 0x1F3A2A, alpha: 0.55)
        // Increase Contrast: alpha 0.70, color unchanged
        assertHex(v(.readySoftTint, .light, ic: true), 0xE1F5E7, alpha: 0.70)
        assertHex(v(.readySoftTint, .dark, ic: true), 0x1F3A2A, alpha: 0.70)
    }

    func testReadySoftOpaqueValues() {
        for ic in [false, true] {
            assertHex(v(.readySoftOpaque, .light, ic: ic), 0xE1F5E7, alpha: 1.0, "ic=\(ic)")
            assertHex(v(.readySoftOpaque, .dark, ic: ic), 0x1F3A2A, alpha: 1.0, "ic=\(ic)")
        }
    }

    // ASSUMED signature (not in the spec): RGBA(hex: UInt32, alpha: Double).
    func testRGBAHexBoundaryBytes() {
        let c = RGBA(hex: 0x7F80FF, alpha: 1)
        XCTAssertEqual(c.r, 127.0 / 255, accuracy: 1e-9)
        XCTAssertEqual(c.g, 128.0 / 255, accuracy: 1e-9)
        XCTAssertEqual(c.b, 1.0, accuracy: 1e-9)
        let z = RGBA(hex: 0x000000, alpha: 1)
        XCTAssertEqual(z.r, 0, accuracy: 1e-9)
        XCTAssertEqual(z.g, 0, accuracy: 1e-9)
        XCTAssertEqual(z.b, 0, accuracy: 1e-9)
    }
}
