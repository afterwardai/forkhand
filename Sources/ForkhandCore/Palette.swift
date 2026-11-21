import Foundation

// Generated from @primer/primitives 7.10.0, the source of primer/github-vscode-theme (MIT License), with the same overrides that theme applies.
// GitHub Dark Classic is primer/github-vscode-theme-dark-classic, kept from before. To change a colour, regenerate; don't edit a value here.

/// A colour as sRGB hex and an opacity, so the palettes can live outside the UI and be tested.
public struct RGBA: Sendable, Hashable {
    public let hex: UInt32
    public let alpha: Double
    public init(_ hex: UInt32, _ alpha: Double = 1) { self.hex = hex; self.alpha = alpha }
    public var red: Double { Double((hex >> 16) & 0xFF) / 255 }
    public var green: Double { Double((hex >> 8) & 0xFF) / 255 }
    public var blue: Double { Double(hex & 0xFF) / 255 }
    public var css: String { String(format: "#%06x", hex) }

    /// Relative luminance, as WCAG defines it.
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(red) + 0.7152 * lin(green) + 0.0722 * lin(blue)
    }
    /// WCAG contrast ratio against another opaque colour, from 1 to 21.
    public func contrast(with other: RGBA) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// Every colour the app uses, by role.
public struct Palette: Sendable, Hashable {
    public let background: RGBA
    public let sidebar: RGBA
    public let inset: RGBA
    public let card: RGBA
    public let popover: RGBA
    public let secondary: RGBA
    public let secondaryHover: RGBA
    public let hover: RGBA
    public let foreground: RGBA
    public let muted: RGBA
    public let faint: RGBA
    public let onEmphasis: RGBA
    public let border: RGBA
    public let borderMuted: RGBA
    public let borderStrong: RGBA
    public let accent: RGBA
    public let accentEmphasis: RGBA
    public let success: RGBA
    public let warning: RGBA
    public let danger: RGBA
    public let dangerEmphasis: RGBA
    public let done: RGBA
    public let agent: RGBA
    public let cta: RGBA
    public let ctaHover: RGBA
    public let ctaPressed: RGBA
    public let ctaText: RGBA
    public let addRow: RGBA
    public let addGutter: RGBA
    public let addWord: RGBA
    public let delRow: RGBA
    public let delGutter: RGBA
    public let delWord: RGBA
    public let hunk: RGBA
    public let synKeyword: RGBA
    public let synString: RGBA
    public let synConstant: RGBA
    public let synComment: RGBA
    public let synEntity: RGBA
    public let synVariable: RGBA
    public let lanes: [RGBA]
}

public enum AppTheme: String, CaseIterable, Sendable, Identifiable {
    case forkhandDark, forkhandLight, darkDefault, darkHighContrast, darkColorblind, darkDimmed, lightDefault, lightHighContrast, lightColorblind, darkClassic
    public var id: String { rawValue }
    public static let standard = AppTheme.forkhandDark

    public var title: String {
        switch self {
        case .forkhandDark: "forkhand Dark"
        case .forkhandLight: "forkhand Light"
        case .darkDefault: "GitHub Dark Default"
        case .darkHighContrast: "GitHub Dark High Contrast"
        case .darkColorblind: "GitHub Dark Colorblind"
        case .darkDimmed: "GitHub Dark Dimmed"
        case .lightDefault: "GitHub Light Default"
        case .lightHighContrast: "GitHub Light High Contrast"
        case .lightColorblind: "GitHub Light Colorblind"
        case .darkClassic: "GitHub Dark Classic"
        }
    }

    public var isDark: Bool {
        switch self { case .forkhandLight, .lightDefault, .lightHighContrast, .lightColorblind: false; default: true }
    }

    public var palette: Palette {
        switch self {
        case .forkhandDark: .forkhandDark
        case .forkhandLight: .forkhandLight
        case .darkDefault: Palette(
            background: RGBA(0x0D1117),
            sidebar: RGBA(0x010409),
            inset: RGBA(0x010409),
            card: RGBA(0x161B22),
            popover: RGBA(0x161B22),
            secondary: RGBA(0x21262D),
            secondaryHover: RGBA(0x30363D),
            hover: RGBA(0x6E7681, 0.4),
            foreground: RGBA(0xE6EDF3),
            muted: RGBA(0x7D8590),
            faint: RGBA(0x6E7681),
            onEmphasis: RGBA(0xFFFFFF),
            border: RGBA(0x30363D),
            borderMuted: RGBA(0x21262D),
            borderStrong: RGBA(0x6E7681),
            accent: RGBA(0x2F81F7),
            accentEmphasis: RGBA(0x1F6FEB),
            success: RGBA(0x3FB950),
            warning: RGBA(0xD29922),
            danger: RGBA(0xF85149),
            dangerEmphasis: RGBA(0xDA3633),
            done: RGBA(0xA371F7),
            agent: RGBA(0xDB6D28),
            cta: RGBA(0x238636),
            ctaHover: RGBA(0x2EA043),
            ctaPressed: RGBA(0x238636),
            ctaText: RGBA(0xFFFFFF),
            addRow: RGBA(0x2EA043, 0.15),
            addGutter: RGBA(0x3FB950, 0.3),
            addWord: RGBA(0x2EA043, 0.4),
            delRow: RGBA(0xF85149, 0.15),
            delGutter: RGBA(0xF85149, 0.3),
            delWord: RGBA(0xF85149, 0.4),
            hunk: RGBA(0x388BFD, 0.4),
            synKeyword: RGBA(0xFF7B72),
            synString: RGBA(0xA5D6FF),
            synConstant: RGBA(0x79C0FF),
            synComment: RGBA(0x8B949E),
            synEntity: RGBA(0xD2A8FF),
            synVariable: RGBA(0xFFA657),
            lanes: [RGBA(0x58A6FF), RGBA(0xF778BA), RGBA(0xBC8CFF), RGBA(0xF0883E), RGBA(0xD29922), RGBA(0x3FB950)])
        case .darkHighContrast: Palette(
            background: RGBA(0x0A0C10),
            sidebar: RGBA(0x010409),
            inset: RGBA(0x010409),
            card: RGBA(0x272B33),
            popover: RGBA(0x272B33),
            secondary: RGBA(0x272B33),
            secondaryHover: RGBA(0x525964),
            hover: RGBA(0x9EA7B3, 0.4),
            foreground: RGBA(0xF0F3F6),
            muted: RGBA(0xF0F3F6),
            faint: RGBA(0x9EA7B3),
            onEmphasis: RGBA(0x0A0C10),
            border: RGBA(0x7A828E),
            borderMuted: RGBA(0x7A828E),
            borderStrong: RGBA(0x9EA7B3),
            accent: RGBA(0x71B7FF),
            accentEmphasis: RGBA(0x409EFF),
            success: RGBA(0x26CD4D),
            warning: RGBA(0xF0B72F),
            danger: RGBA(0xFF6A69),
            dangerEmphasis: RGBA(0xFF6A69),
            done: RGBA(0xB780FF),
            agent: RGBA(0xE7811D),
            cta: RGBA(0x09B43A),
            ctaHover: RGBA(0x26CD4D),
            ctaPressed: RGBA(0x09B43A),
            ctaText: RGBA(0x0A0C10),
            addRow: RGBA(0x09B43A, 0.15),
            addGutter: RGBA(0x26CD4D, 0.3),
            addWord: RGBA(0x09B43A),
            delRow: RGBA(0xFF6A69, 0.15),
            delGutter: RGBA(0xFF6A69, 0.3),
            delWord: RGBA(0xFF6A69),
            hunk: RGBA(0x409EFF, 0.4),
            synKeyword: RGBA(0xFF9492),
            synString: RGBA(0xADDCFF),
            synConstant: RGBA(0x91CBFF),
            synComment: RGBA(0xBDC4CC),
            synEntity: RGBA(0xDBB7FF),
            synVariable: RGBA(0xFFB757),
            lanes: [RGBA(0x71B7FF), RGBA(0xFF8DC7), RGBA(0xCB9EFF), RGBA(0xFE9A2D), RGBA(0xF0B72F), RGBA(0x26CD4D)])
        case .darkColorblind: Palette(
            background: RGBA(0x0D1117),
            sidebar: RGBA(0x010409),
            inset: RGBA(0x010409),
            card: RGBA(0x161B22),
            popover: RGBA(0x161B22),
            secondary: RGBA(0x21262D),
            secondaryHover: RGBA(0x30363D),
            hover: RGBA(0x6E7681, 0.4),
            foreground: RGBA(0xC9D1D9),
            muted: RGBA(0x8B949E),
            faint: RGBA(0x6E7681),
            onEmphasis: RGBA(0xFFFFFF),
            border: RGBA(0x30363D),
            borderMuted: RGBA(0x21262D),
            borderStrong: RGBA(0x6E7681),
            accent: RGBA(0x58A6FF),
            accentEmphasis: RGBA(0x1F6FEB),
            success: RGBA(0x58A6FF),
            warning: RGBA(0xD29922),
            danger: RGBA(0xD47616),
            dangerEmphasis: RGBA(0xB76100),
            done: RGBA(0xA371F7),
            agent: RGBA(0xDB61A2),
            cta: RGBA(0x1F6FEB),
            ctaHover: RGBA(0x388BFD),
            ctaPressed: RGBA(0x1F6FEB),
            ctaText: RGBA(0xFFFFFF),
            addRow: RGBA(0x388BFD, 0.15),
            addGutter: RGBA(0x58A6FF, 0.3),
            addWord: RGBA(0x388BFD, 0.4),
            delRow: RGBA(0xD47616, 0.15),
            delGutter: RGBA(0xD47616, 0.3),
            delWord: RGBA(0xD47616, 0.4),
            hunk: RGBA(0x388BFD, 0.4),
            synKeyword: RGBA(0xEC8E2C),
            synString: RGBA(0xA5D6FF),
            synConstant: RGBA(0x79C0FF),
            synComment: RGBA(0x8B949E),
            synEntity: RGBA(0xD2A8FF),
            synVariable: RGBA(0xFDAC54),
            lanes: [RGBA(0x58A6FF), RGBA(0xF778BA), RGBA(0xBC8CFF), RGBA(0xEC8E2C), RGBA(0xD29922), RGBA(0x58A6FF)])
        case .darkDimmed: Palette(
            background: RGBA(0x22272E),
            sidebar: RGBA(0x1C2128),
            inset: RGBA(0x1C2128),
            card: RGBA(0x2D333B),
            popover: RGBA(0x2D333B),
            secondary: RGBA(0x373E47),
            secondaryHover: RGBA(0x444C56),
            hover: RGBA(0x636E7B, 0.4),
            foreground: RGBA(0xADBAC7),
            muted: RGBA(0x768390),
            faint: RGBA(0x636E7B),
            onEmphasis: RGBA(0xCDD9E5),
            border: RGBA(0x444C56),
            borderMuted: RGBA(0x373E47),
            borderStrong: RGBA(0x636E7B),
            accent: RGBA(0x539BF5),
            accentEmphasis: RGBA(0x316DCA),
            success: RGBA(0x57AB5A),
            warning: RGBA(0xC69026),
            danger: RGBA(0xE5534B),
            dangerEmphasis: RGBA(0xC93C37),
            done: RGBA(0x986EE2),
            agent: RGBA(0xCC6B2C),
            cta: RGBA(0x347D39),
            ctaHover: RGBA(0x46954A),
            ctaPressed: RGBA(0x347D39),
            ctaText: RGBA(0xFFFFFF),
            addRow: RGBA(0x46954A, 0.15),
            addGutter: RGBA(0x57AB5A, 0.3),
            addWord: RGBA(0x46954A, 0.4),
            delRow: RGBA(0xE5534B, 0.15),
            delGutter: RGBA(0xE5534B, 0.3),
            delWord: RGBA(0xE5534B, 0.4),
            hunk: RGBA(0x4184E4, 0.4),
            synKeyword: RGBA(0xF47067),
            synString: RGBA(0x96D0FF),
            synConstant: RGBA(0x6CB6FF),
            synComment: RGBA(0x768390),
            synEntity: RGBA(0xDCBDFB),
            synVariable: RGBA(0xF69D50),
            lanes: [RGBA(0x539BF5), RGBA(0xE275AD), RGBA(0xB083F0), RGBA(0xE0823D), RGBA(0xC69026), RGBA(0x57AB5A)])
        case .lightDefault: Palette(
            background: RGBA(0xFFFFFF),
            sidebar: RGBA(0xF6F8FA),
            inset: RGBA(0xF6F8FA),
            card: RGBA(0xF6F8FA),
            popover: RGBA(0xFFFFFF),
            secondary: RGBA(0xF6F8FA),
            secondaryHover: RGBA(0xF3F4F6),
            hover: RGBA(0xAFB8C1, 0.2),
            foreground: RGBA(0x1F2328),
            muted: RGBA(0x656D76),
            faint: RGBA(0x6E7781),
            onEmphasis: RGBA(0xFFFFFF),
            border: RGBA(0xD0D7DE),
            borderMuted: RGBA(0xD8DEE4),
            borderStrong: RGBA(0x6E7781),
            accent: RGBA(0x0969DA),
            accentEmphasis: RGBA(0x0969DA),
            success: RGBA(0x1A7F37),
            warning: RGBA(0x9A6700),
            danger: RGBA(0xCF222E),
            dangerEmphasis: RGBA(0xCF222E),
            done: RGBA(0x8250DF),
            agent: RGBA(0xBC4C00),
            cta: RGBA(0x1F883D),
            ctaHover: RGBA(0x1A7F37),
            ctaPressed: RGBA(0x298E46),
            ctaText: RGBA(0xFFFFFF),
            addRow: RGBA(0xE6FFEC),
            addGutter: RGBA(0xCCFFD8),
            addWord: RGBA(0xABF2BC),
            delRow: RGBA(0xFFEBE9),
            delGutter: RGBA(0xFFD7D5),
            delWord: RGBA(0xFF8182, 0.4),
            hunk: RGBA(0x54AEFF, 0.4),
            synKeyword: RGBA(0xCF222E),
            synString: RGBA(0x0A3069),
            synConstant: RGBA(0x0550AE),
            synComment: RGBA(0x6E7781),
            synEntity: RGBA(0x8250DF),
            synVariable: RGBA(0x953800),
            lanes: [RGBA(0x0969DA), RGBA(0xBF3989), RGBA(0x8250DF), RGBA(0xBC4C00), RGBA(0x9A6700), RGBA(0x1A7F37)])
        case .lightHighContrast: Palette(
            background: RGBA(0xFFFFFF),
            sidebar: RGBA(0xFFFFFF),
            inset: RGBA(0xFFFFFF),
            card: RGBA(0xE7ECF0),
            popover: RGBA(0xFFFFFF),
            secondary: RGBA(0xE7ECF0),
            secondaryHover: RGBA(0xCED5DC),
            hover: RGBA(0xACB6C0, 0.2),
            foreground: RGBA(0x0E1116),
            muted: RGBA(0x0E1116),
            faint: RGBA(0x66707B),
            onEmphasis: RGBA(0xFFFFFF),
            border: RGBA(0x20252C),
            borderMuted: RGBA(0x88929D),
            borderStrong: RGBA(0x66707B),
            accent: RGBA(0x0349B4),
            accentEmphasis: RGBA(0x0349B4),
            success: RGBA(0x055D20),
            warning: RGBA(0x744500),
            danger: RGBA(0xA0111F),
            dangerEmphasis: RGBA(0xA0111F),
            done: RGBA(0x622CBC),
            agent: RGBA(0x873800),
            cta: RGBA(0x055D20),
            ctaHover: RGBA(0x024C1A),
            ctaPressed: RGBA(0x024116),
            ctaText: RGBA(0xFFFFFF),
            addRow: RGBA(0xE6FFEC),
            addGutter: RGBA(0xCCFFD8),
            addWord: RGBA(0x055D20),
            delRow: RGBA(0xFFF0EE),
            delGutter: RGBA(0xFFD7D5),
            delWord: RGBA(0xA0111F),
            hunk: RGBA(0x9CD7FF),
            synKeyword: RGBA(0xA0111F),
            synString: RGBA(0x032563),
            synConstant: RGBA(0x023B95),
            synComment: RGBA(0x66707B),
            synEntity: RGBA(0x622CBC),
            synVariable: RGBA(0x702C00),
            lanes: [RGBA(0x0349B4), RGBA(0x971368), RGBA(0x622CBC), RGBA(0x873800), RGBA(0x744500), RGBA(0x055D20)])
        case .lightColorblind: Palette(
            background: RGBA(0xFFFFFF),
            sidebar: RGBA(0xF6F8FA),
            inset: RGBA(0xF6F8FA),
            card: RGBA(0xF6F8FA),
            popover: RGBA(0xFFFFFF),
            secondary: RGBA(0xF6F8FA),
            secondaryHover: RGBA(0xF3F4F6),
            hover: RGBA(0xAFB8C1, 0.2),
            foreground: RGBA(0x24292F),
            muted: RGBA(0x57606A),
            faint: RGBA(0x6E7781),
            onEmphasis: RGBA(0xFFFFFF),
            border: RGBA(0xD0D7DE),
            borderMuted: RGBA(0xD8DEE4),
            borderStrong: RGBA(0x6E7781),
            accent: RGBA(0x0969DA),
            accentEmphasis: RGBA(0x0969DA),
            success: RGBA(0x0969DA),
            warning: RGBA(0x9A6700),
            danger: RGBA(0xB35900),
            dangerEmphasis: RGBA(0xB35900),
            done: RGBA(0x8250DF),
            agent: RGBA(0xBF3989),
            cta: RGBA(0x0969DA),
            ctaHover: RGBA(0x0967D3),
            ctaPressed: RGBA(0x0967D3),
            ctaText: RGBA(0xFFFFFF),
            addRow: RGBA(0xDDF4FF, 0.5),
            addGutter: RGBA(0x54AEFF, 0.4),
            addWord: RGBA(0x54AEFF, 0.4),
            delRow: RGBA(0xFFF5E8, 0.5),
            delGutter: RGBA(0xF79939, 0.4),
            delWord: RGBA(0xFFBC6D, 0.5),
            hunk: RGBA(0x54AEFF, 0.4),
            synKeyword: RGBA(0xB35900),
            synString: RGBA(0x0A3069),
            synConstant: RGBA(0x0550AE),
            synComment: RGBA(0x6E7781),
            synEntity: RGBA(0x8250DF),
            synVariable: RGBA(0x8A4600),
            lanes: [RGBA(0x0969DA), RGBA(0xBF3989), RGBA(0x8250DF), RGBA(0xB35900), RGBA(0x9A6700), RGBA(0x0969DA)])
        case .darkClassic: Palette(
            background: RGBA(0x24292E),
            sidebar: RGBA(0x1F2428),
            inset: RGBA(0x1F2428),
            card: RGBA(0x2B3036),
            popover: RGBA(0x2F363D),
            secondary: RGBA(0x39414A),
            secondaryHover: RGBA(0x444D56),
            hover: RGBA(0x39414A),
            foreground: RGBA(0xE1E4E8),
            muted: RGBA(0x959DA5),
            faint: RGBA(0x7D858E),
            onEmphasis: RGBA(0xFFFFFF),
            border: RGBA(0x1B1F23),
            borderMuted: RGBA(0x1F2428),
            borderStrong: RGBA(0x444D56),
            accent: RGBA(0x79B8FF),
            accentEmphasis: RGBA(0x0366D6),
            success: RGBA(0x34D058),
            warning: RGBA(0xF9C513),
            danger: RGBA(0xEA4A5A),
            dangerEmphasis: RGBA(0xD73A49),
            done: RGBA(0xB392F0),
            agent: RGBA(0xF9826C),
            cta: RGBA(0x176F2C),
            ctaHover: RGBA(0x22863A),
            ctaPressed: RGBA(0x165C26),
            ctaText: RGBA(0xDCFFE4),
            addRow: RGBA(0x28A745, 0.16),
            addGutter: RGBA(0x34D058, 0.26),
            addWord: RGBA(0x34D058, 0.38),
            delRow: RGBA(0xD73A49, 0.17),
            delGutter: RGBA(0xEA4A5A, 0.28),
            delWord: RGBA(0xEA4A5A, 0.4),
            hunk: RGBA(0x2188FF, 0.12),
            synKeyword: RGBA(0xF97583),
            synString: RGBA(0x9ECBFF),
            synConstant: RGBA(0x79B8FF),
            synComment: RGBA(0x6A737D),
            synEntity: RGBA(0xB392F0),
            synVariable: RGBA(0xFFAB70),
            lanes: [RGBA(0x79B8FF), RGBA(0xF692CE), RGBA(0xB392F0), RGBA(0xFFAB70), RGBA(0xFFEA7F), RGBA(0x85E89D)])
        }
    }
}
