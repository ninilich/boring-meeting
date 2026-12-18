import Foundation

nonisolated struct RGBA: Equatable {
    var r, g, b, a: Double

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    /// 0xRRGGBB plus alpha.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xFF) / 255,
                  Double((hex >> 8) & 0xFF) / 255,
                  Double(hex & 0xFF) / 255,
                  alpha)
    }

    static func white(_ a: Double) -> RGBA { RGBA(1, 1, 1, a) }
    static func black(_ a: Double) -> RGBA { RGBA(0, 0, 0, a) }
}

nonisolated enum BMScheme: Equatable { case light, dark }

nonisolated enum BMToken: CaseIterable {
    case buttonFill, ring, tint, hairline, chip, chipHover, cardFill,
         recordSoft, startTop, startBottom, stopTop, stopBottom, neutralTop, neutralBottom, buttonHighlight,
         readySoftTint, readySoftOpaque,
         startBorder, stopBorder, startGlow, stopGlow, readyRing
}

nonisolated enum BMSystemColor: Equatable {
    case red, orange, gray, green, label, secondaryLabel, tertiaryLabel, quaternaryLabel,
         separator, windowBackground, textBackground
}

nonisolated enum BMRole: CaseIterable {
    case record, neutral, warning, success, meterOff, text, caption, separator, readingSurface
}

/// Pure color tokens shared by the main window and the compact panel.
nonisolated enum BMPalette {
    static func value(_ token: BMToken, scheme: BMScheme, increaseContrast: Bool) -> RGBA {
        let light = scheme == .light
        let ic = increaseContrast
        // `label` RGB is black in light, white in dark.
        let label: (Double) -> RGBA = { light ? .black($0) : .white($0) }
        switch token {
        case .buttonFill:
            return light ? .white(0.92) : RGBA(hex: 0x2C2C2E, alpha: 0.92)
        case .ring:
            if ic { return label(0.60) }
            return light ? .black(0.14) : .white(0.22)
        case .tint:
            return light ? .white(0.35) : .black(0.25)
        case .hairline:
            if ic { return label(0.50) }
            return light ? .black(0.12) : .white(0.18)
        case .chip:
            return light ? .black(0.07) : .white(0.12)
        case .chipHover:
            return light ? .black(0.12) : .white(0.20)
        case .cardFill:
            if ic { return light ? .black(0.08) : .white(0.12) }
            return light ? .black(0.04) : .white(0.06)
        case .recordSoft:
            let alpha = ic ? (light ? 0.18 : 0.24) : (light ? 0.10 : 0.16)
            return RGBA(hex: light ? 0xFF3B30 : 0xFF453A, alpha: alpha)
        case .startTop:
            return RGBA(hex: light ? 0xD4F2DE : 0x2F5A40)
        case .startBottom:
            return RGBA(hex: light ? 0xA4DFB9 : 0x244A33)
        case .stopTop:
            return RGBA(hex: light ? 0xFAD9D6 : 0x5A2A25)
        case .stopBottom:
            return RGBA(hex: light ? 0xF2B3AE : 0x47201C)
        case .neutralTop:
            return RGBA(hex: light ? 0xF2F2F4 : 0x3A3A3C)
        case .neutralBottom:
            return RGBA(hex: light ? 0xE3E3E6 : 0x2C2C2E)
        case .buttonHighlight:
            return .white(light ? 0.70 : 0.10)
        case .readySoftTint:
            return RGBA(hex: light ? 0xE1F5E7 : 0x1F3A2A, alpha: ic ? 0.70 : 0.55)
        case .readySoftOpaque:
            return RGBA(hex: light ? 0xE1F5E7 : 0x1F3A2A)
        case .startBorder:
            if ic { return label(0.50) }
            return light ? RGBA(hex: 0x248A3D, alpha: 0.70) : RGBA(hex: 0x30D158, alpha: 0.60)
        case .stopBorder:
            if ic { return label(0.50) }
            return light ? RGBA(hex: 0xFF3B30, alpha: 0.60) : RGBA(hex: 0xFF453A, alpha: 0.55)
        case .startGlow:
            return light ? RGBA(hex: 0x248A3D, alpha: 0.20) : RGBA(hex: 0x30D158, alpha: 0.16)
        case .stopGlow:
            return light ? RGBA(hex: 0xFF3B30, alpha: 0.18) : RGBA(hex: 0xFF453A, alpha: 0.14)
        case .readyRing:
            return RGBA(hex: light ? 0x34C759 : 0x30D158, alpha: ic ? 1.0 : 0.85)
        }
    }

    static func system(_ role: BMRole, increaseContrast: Bool) -> BMSystemColor {
        switch role {
        case .record: return .red
        case .neutral: return .gray
        case .warning: return .orange
        case .success: return .green
        case .meterOff: return increaseContrast ? .tertiaryLabel : .quaternaryLabel
        case .text: return .label
        case .caption: return increaseContrast ? .label : .secondaryLabel
        case .separator: return .separator
        case .readingSurface: return .textBackground
        }
    }
}
