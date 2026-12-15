//! Port of `Palette.swift`. The GitHub palettes were generated from @primer/primitives 7.10.0, the source of
//! primer/github-vscode-theme (MIT License), with the same overrides that theme applies. GitHub Dark Classic is
//! primer/github-vscode-theme-dark-classic. To change a colour, regenerate; don't edit a value here.

use serde::{Deserialize, Serialize};

use crate::forkhand_themes::{FORKHAND_DARK, FORKHAND_LIGHT};

/// A colour as sRGB hex and an opacity, so the palettes can live outside the UI and be tested.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RGBA {
    pub hex: u32,
    pub alpha: f64,
}

impl RGBA {
    pub const fn new(hex: u32, alpha: f64) -> Self {
        Self { hex, alpha }
    }
    /// An opaque colour.
    pub const fn rgb(hex: u32) -> Self {
        Self::new(hex, 1.0)
    }
    pub fn red(self) -> f64 {
        f64::from((self.hex >> 16) & 0xFF) / 255.0
    }
    pub fn green(self) -> f64 {
        f64::from((self.hex >> 8) & 0xFF) / 255.0
    }
    pub fn blue(self) -> f64 {
        f64::from(self.hex & 0xFF) / 255.0
    }
    /// `#rrggbb`; the opacity is not part of it.
    pub fn css(self) -> String {
        format!("#{:06x}", self.hex)
    }

    /// Relative luminance, as WCAG defines it.
    pub fn luminance(self) -> f64 {
        let lin = |c: f64| if c <= 0.03928 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) };
        0.2126 * lin(self.red()) + 0.7152 * lin(self.green()) + 0.0722 * lin(self.blue())
    }

    /// WCAG contrast ratio against another opaque colour, from 1 to 21.
    pub fn contrast(self, other: RGBA) -> f64 {
        let (a, b) = (self.luminance(), other.luminance());
        (a.max(b) + 0.05) / (a.min(b) + 0.05)
    }
}

/// Every colour the app uses, by role.
#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Palette {
    pub background: RGBA,
    pub sidebar: RGBA,
    pub inset: RGBA,
    pub card: RGBA,
    pub popover: RGBA,
    pub secondary: RGBA,
    pub secondary_hover: RGBA,
    pub hover: RGBA,
    pub foreground: RGBA,
    pub muted: RGBA,
    pub faint: RGBA,
    pub on_emphasis: RGBA,
    pub border: RGBA,
    pub border_muted: RGBA,
    pub border_strong: RGBA,
    pub accent: RGBA,
    pub accent_emphasis: RGBA,
    pub success: RGBA,
    pub warning: RGBA,
    pub danger: RGBA,
    pub danger_emphasis: RGBA,
    pub done: RGBA,
    pub agent: RGBA,
    pub cta: RGBA,
    pub cta_hover: RGBA,
    pub cta_pressed: RGBA,
    pub cta_text: RGBA,
    pub add_row: RGBA,
    pub add_gutter: RGBA,
    pub add_word: RGBA,
    pub del_row: RGBA,
    pub del_gutter: RGBA,
    pub del_word: RGBA,
    pub hunk: RGBA,
    pub syn_keyword: RGBA,
    pub syn_string: RGBA,
    pub syn_constant: RGBA,
    pub syn_comment: RGBA,
    pub syn_entity: RGBA,
    pub syn_variable: RGBA,
    pub lanes: &'static [RGBA],
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AppTheme {
    ForkhandDark,
    /// `AppTheme.standard`.
    #[default]
    ForkhandLight,
    DarkDefault,
    DarkHighContrast,
    DarkColorblind,
    DarkDimmed,
    LightDefault,
    LightHighContrast,
    LightColorblind,
    DarkClassic,
}

impl AppTheme {
    pub const STANDARD: AppTheme = AppTheme::ForkhandLight;
    pub const ALL: [AppTheme; 10] = [
        AppTheme::ForkhandDark,
        AppTheme::ForkhandLight,
        AppTheme::DarkDefault,
        AppTheme::DarkHighContrast,
        AppTheme::DarkColorblind,
        AppTheme::DarkDimmed,
        AppTheme::LightDefault,
        AppTheme::LightHighContrast,
        AppTheme::LightColorblind,
        AppTheme::DarkClassic,
    ];

    /// The Swift raw value, as saved under `appTheme`.
    pub fn raw_value(self) -> &'static str {
        match self {
            AppTheme::ForkhandDark => "forkhandDark",
            AppTheme::ForkhandLight => "forkhandLight",
            AppTheme::DarkDefault => "darkDefault",
            AppTheme::DarkHighContrast => "darkHighContrast",
            AppTheme::DarkColorblind => "darkColorblind",
            AppTheme::DarkDimmed => "darkDimmed",
            AppTheme::LightDefault => "lightDefault",
            AppTheme::LightHighContrast => "lightHighContrast",
            AppTheme::LightColorblind => "lightColorblind",
            AppTheme::DarkClassic => "darkClassic",
        }
    }

    pub fn from_raw_value(raw: &str) -> Option<AppTheme> {
        Self::ALL.into_iter().find(|t| t.raw_value() == raw)
    }

    pub fn title(self) -> &'static str {
        match self {
            AppTheme::ForkhandDark => "forkhand Dark",
            AppTheme::ForkhandLight => "forkhand Light",
            AppTheme::DarkDefault => "GitHub Dark Default",
            AppTheme::DarkHighContrast => "GitHub Dark High Contrast",
            AppTheme::DarkColorblind => "GitHub Dark Colorblind",
            AppTheme::DarkDimmed => "GitHub Dark Dimmed",
            AppTheme::LightDefault => "GitHub Light Default",
            AppTheme::LightHighContrast => "GitHub Light High Contrast",
            AppTheme::LightColorblind => "GitHub Light Colorblind",
            AppTheme::DarkClassic => "GitHub Dark Classic",
        }
    }

    pub fn is_dark(self) -> bool {
        !matches!(self, AppTheme::ForkhandLight | AppTheme::LightDefault | AppTheme::LightHighContrast | AppTheme::LightColorblind)
    }

    pub fn palette(self) -> Palette {
        match self {
            AppTheme::ForkhandDark => FORKHAND_DARK,
            AppTheme::ForkhandLight => FORKHAND_LIGHT,
            AppTheme::DarkDefault => DARK_DEFAULT,
            AppTheme::DarkHighContrast => DARK_HIGH_CONTRAST,
            AppTheme::DarkColorblind => DARK_COLORBLIND,
            AppTheme::DarkDimmed => DARK_DIMMED,
            AppTheme::LightDefault => LIGHT_DEFAULT,
            AppTheme::LightHighContrast => LIGHT_HIGH_CONTRAST,
            AppTheme::LightColorblind => LIGHT_COLORBLIND,
            AppTheme::DarkClassic => DARK_CLASSIC,
        }
    }
}

pub const DARK_DEFAULT: Palette = Palette {
    background: RGBA::rgb(0x0D1117),
    sidebar: RGBA::rgb(0x010409),
    inset: RGBA::rgb(0x010409),
    card: RGBA::rgb(0x161B22),
    popover: RGBA::rgb(0x161B22),
    secondary: RGBA::rgb(0x21262D),
    secondary_hover: RGBA::rgb(0x30363D),
    hover: RGBA::new(0x6E7681, 0.4),
    foreground: RGBA::rgb(0xE6EDF3),
    muted: RGBA::rgb(0x7D8590),
    faint: RGBA::rgb(0x6E7681),
    on_emphasis: RGBA::rgb(0xFFFFFF),
    border: RGBA::rgb(0x30363D),
    border_muted: RGBA::rgb(0x21262D),
    border_strong: RGBA::rgb(0x6E7681),
    accent: RGBA::rgb(0x2F81F7),
    accent_emphasis: RGBA::rgb(0x1F6FEB),
    success: RGBA::rgb(0x3FB950),
    warning: RGBA::rgb(0xD29922),
    danger: RGBA::rgb(0xF85149),
    danger_emphasis: RGBA::rgb(0xDA3633),
    done: RGBA::rgb(0xA371F7),
    agent: RGBA::rgb(0xDB6D28),
    cta: RGBA::rgb(0x238636),
    cta_hover: RGBA::rgb(0x2EA043),
    cta_pressed: RGBA::rgb(0x238636),
    cta_text: RGBA::rgb(0xFFFFFF),
    add_row: RGBA::new(0x2EA043, 0.15),
    add_gutter: RGBA::new(0x3FB950, 0.3),
    add_word: RGBA::new(0x2EA043, 0.4),
    del_row: RGBA::new(0xF85149, 0.15),
    del_gutter: RGBA::new(0xF85149, 0.3),
    del_word: RGBA::new(0xF85149, 0.4),
    hunk: RGBA::new(0x388BFD, 0.4),
    syn_keyword: RGBA::rgb(0xFF7B72),
    syn_string: RGBA::rgb(0xA5D6FF),
    syn_constant: RGBA::rgb(0x79C0FF),
    syn_comment: RGBA::rgb(0x8B949E),
    syn_entity: RGBA::rgb(0xD2A8FF),
    syn_variable: RGBA::rgb(0xFFA657),
    lanes: &[RGBA::rgb(0x58A6FF), RGBA::rgb(0xF778BA), RGBA::rgb(0xBC8CFF), RGBA::rgb(0xF0883E), RGBA::rgb(0xD29922), RGBA::rgb(0x3FB950)],
};

pub const DARK_HIGH_CONTRAST: Palette = Palette {
    background: RGBA::rgb(0x0A0C10),
    sidebar: RGBA::rgb(0x010409),
    inset: RGBA::rgb(0x010409),
    card: RGBA::rgb(0x272B33),
    popover: RGBA::rgb(0x272B33),
    secondary: RGBA::rgb(0x272B33),
    secondary_hover: RGBA::rgb(0x525964),
    hover: RGBA::new(0x9EA7B3, 0.4),
    foreground: RGBA::rgb(0xF0F3F6),
    muted: RGBA::rgb(0xF0F3F6),
    faint: RGBA::rgb(0x9EA7B3),
    on_emphasis: RGBA::rgb(0x0A0C10),
    border: RGBA::rgb(0x7A828E),
    border_muted: RGBA::rgb(0x7A828E),
    border_strong: RGBA::rgb(0x9EA7B3),
    accent: RGBA::rgb(0x71B7FF),
    accent_emphasis: RGBA::rgb(0x409EFF),
    success: RGBA::rgb(0x26CD4D),
    warning: RGBA::rgb(0xF0B72F),
    danger: RGBA::rgb(0xFF6A69),
    danger_emphasis: RGBA::rgb(0xFF6A69),
    done: RGBA::rgb(0xB780FF),
    agent: RGBA::rgb(0xE7811D),
    cta: RGBA::rgb(0x09B43A),
    cta_hover: RGBA::rgb(0x26CD4D),
    cta_pressed: RGBA::rgb(0x09B43A),
    cta_text: RGBA::rgb(0x0A0C10),
    add_row: RGBA::new(0x09B43A, 0.15),
    add_gutter: RGBA::new(0x26CD4D, 0.3),
    add_word: RGBA::rgb(0x09B43A),
    del_row: RGBA::new(0xFF6A69, 0.15),
    del_gutter: RGBA::new(0xFF6A69, 0.3),
    del_word: RGBA::rgb(0xFF6A69),
    hunk: RGBA::new(0x409EFF, 0.4),
    syn_keyword: RGBA::rgb(0xFF9492),
    syn_string: RGBA::rgb(0xADDCFF),
    syn_constant: RGBA::rgb(0x91CBFF),
    syn_comment: RGBA::rgb(0xBDC4CC),
    syn_entity: RGBA::rgb(0xDBB7FF),
    syn_variable: RGBA::rgb(0xFFB757),
    lanes: &[RGBA::rgb(0x71B7FF), RGBA::rgb(0xFF8DC7), RGBA::rgb(0xCB9EFF), RGBA::rgb(0xFE9A2D), RGBA::rgb(0xF0B72F), RGBA::rgb(0x26CD4D)],
};

pub const DARK_COLORBLIND: Palette = Palette {
    background: RGBA::rgb(0x0D1117),
    sidebar: RGBA::rgb(0x010409),
    inset: RGBA::rgb(0x010409),
    card: RGBA::rgb(0x161B22),
    popover: RGBA::rgb(0x161B22),
    secondary: RGBA::rgb(0x21262D),
    secondary_hover: RGBA::rgb(0x30363D),
    hover: RGBA::new(0x6E7681, 0.4),
    foreground: RGBA::rgb(0xC9D1D9),
    muted: RGBA::rgb(0x8B949E),
    faint: RGBA::rgb(0x6E7681),
    on_emphasis: RGBA::rgb(0xFFFFFF),
    border: RGBA::rgb(0x30363D),
    border_muted: RGBA::rgb(0x21262D),
    border_strong: RGBA::rgb(0x6E7681),
    accent: RGBA::rgb(0x58A6FF),
    accent_emphasis: RGBA::rgb(0x1F6FEB),
    success: RGBA::rgb(0x58A6FF),
    warning: RGBA::rgb(0xD29922),
    danger: RGBA::rgb(0xD47616),
    danger_emphasis: RGBA::rgb(0xB76100),
    done: RGBA::rgb(0xA371F7),
    agent: RGBA::rgb(0xDB61A2),
    cta: RGBA::rgb(0x1F6FEB),
    cta_hover: RGBA::rgb(0x388BFD),
    cta_pressed: RGBA::rgb(0x1F6FEB),
    cta_text: RGBA::rgb(0xFFFFFF),
    add_row: RGBA::new(0x388BFD, 0.15),
    add_gutter: RGBA::new(0x58A6FF, 0.3),
    add_word: RGBA::new(0x388BFD, 0.4),
    del_row: RGBA::new(0xD47616, 0.15),
    del_gutter: RGBA::new(0xD47616, 0.3),
    del_word: RGBA::new(0xD47616, 0.4),
    hunk: RGBA::new(0x388BFD, 0.4),
    syn_keyword: RGBA::rgb(0xEC8E2C),
    syn_string: RGBA::rgb(0xA5D6FF),
    syn_constant: RGBA::rgb(0x79C0FF),
    syn_comment: RGBA::rgb(0x8B949E),
    syn_entity: RGBA::rgb(0xD2A8FF),
    syn_variable: RGBA::rgb(0xFDAC54),
    lanes: &[RGBA::rgb(0x58A6FF), RGBA::rgb(0xF778BA), RGBA::rgb(0xBC8CFF), RGBA::rgb(0xEC8E2C), RGBA::rgb(0xD29922), RGBA::rgb(0x58A6FF)],
};

pub const DARK_DIMMED: Palette = Palette {
    background: RGBA::rgb(0x22272E),
    sidebar: RGBA::rgb(0x1C2128),
    inset: RGBA::rgb(0x1C2128),
    card: RGBA::rgb(0x2D333B),
    popover: RGBA::rgb(0x2D333B),
    secondary: RGBA::rgb(0x373E47),
    secondary_hover: RGBA::rgb(0x444C56),
    hover: RGBA::new(0x636E7B, 0.4),
    foreground: RGBA::rgb(0xADBAC7),
    muted: RGBA::rgb(0x768390),
    faint: RGBA::rgb(0x636E7B),
    on_emphasis: RGBA::rgb(0xCDD9E5),
    border: RGBA::rgb(0x444C56),
    border_muted: RGBA::rgb(0x373E47),
    border_strong: RGBA::rgb(0x636E7B),
    accent: RGBA::rgb(0x539BF5),
    accent_emphasis: RGBA::rgb(0x316DCA),
    success: RGBA::rgb(0x57AB5A),
    warning: RGBA::rgb(0xC69026),
    danger: RGBA::rgb(0xE5534B),
    danger_emphasis: RGBA::rgb(0xC93C37),
    done: RGBA::rgb(0x986EE2),
    agent: RGBA::rgb(0xCC6B2C),
    cta: RGBA::rgb(0x347D39),
    cta_hover: RGBA::rgb(0x46954A),
    cta_pressed: RGBA::rgb(0x347D39),
    cta_text: RGBA::rgb(0xFFFFFF),
    add_row: RGBA::new(0x46954A, 0.15),
    add_gutter: RGBA::new(0x57AB5A, 0.3),
    add_word: RGBA::new(0x46954A, 0.4),
    del_row: RGBA::new(0xE5534B, 0.15),
    del_gutter: RGBA::new(0xE5534B, 0.3),
    del_word: RGBA::new(0xE5534B, 0.4),
    hunk: RGBA::new(0x4184E4, 0.4),
    syn_keyword: RGBA::rgb(0xF47067),
    syn_string: RGBA::rgb(0x96D0FF),
    syn_constant: RGBA::rgb(0x6CB6FF),
    syn_comment: RGBA::rgb(0x768390),
    syn_entity: RGBA::rgb(0xDCBDFB),
    syn_variable: RGBA::rgb(0xF69D50),
    lanes: &[RGBA::rgb(0x539BF5), RGBA::rgb(0xE275AD), RGBA::rgb(0xB083F0), RGBA::rgb(0xE0823D), RGBA::rgb(0xC69026), RGBA::rgb(0x57AB5A)],
};

pub const LIGHT_DEFAULT: Palette = Palette {
    background: RGBA::rgb(0xFFFFFF),
    sidebar: RGBA::rgb(0xF6F8FA),
    inset: RGBA::rgb(0xF6F8FA),
    card: RGBA::rgb(0xF6F8FA),
    popover: RGBA::rgb(0xFFFFFF),
    secondary: RGBA::rgb(0xF6F8FA),
    secondary_hover: RGBA::rgb(0xF3F4F6),
    hover: RGBA::new(0xAFB8C1, 0.2),
    foreground: RGBA::rgb(0x1F2328),
    muted: RGBA::rgb(0x656D76),
    faint: RGBA::rgb(0x6E7781),
    on_emphasis: RGBA::rgb(0xFFFFFF),
    border: RGBA::rgb(0xD0D7DE),
    border_muted: RGBA::rgb(0xD8DEE4),
    border_strong: RGBA::rgb(0x6E7781),
    accent: RGBA::rgb(0x0969DA),
    accent_emphasis: RGBA::rgb(0x0969DA),
    success: RGBA::rgb(0x1A7F37),
    warning: RGBA::rgb(0x9A6700),
    danger: RGBA::rgb(0xCF222E),
    danger_emphasis: RGBA::rgb(0xCF222E),
    done: RGBA::rgb(0x8250DF),
    agent: RGBA::rgb(0xBC4C00),
    cta: RGBA::rgb(0x1F883D),
    cta_hover: RGBA::rgb(0x1A7F37),
    cta_pressed: RGBA::rgb(0x298E46),
    cta_text: RGBA::rgb(0xFFFFFF),
    add_row: RGBA::rgb(0xE6FFEC),
    add_gutter: RGBA::rgb(0xCCFFD8),
    add_word: RGBA::rgb(0xABF2BC),
    del_row: RGBA::rgb(0xFFEBE9),
    del_gutter: RGBA::rgb(0xFFD7D5),
    del_word: RGBA::new(0xFF8182, 0.4),
    hunk: RGBA::new(0x54AEFF, 0.4),
    syn_keyword: RGBA::rgb(0xCF222E),
    syn_string: RGBA::rgb(0x0A3069),
    syn_constant: RGBA::rgb(0x0550AE),
    syn_comment: RGBA::rgb(0x6E7781),
    syn_entity: RGBA::rgb(0x8250DF),
    syn_variable: RGBA::rgb(0x953800),
    lanes: &[RGBA::rgb(0x0969DA), RGBA::rgb(0xBF3989), RGBA::rgb(0x8250DF), RGBA::rgb(0xBC4C00), RGBA::rgb(0x9A6700), RGBA::rgb(0x1A7F37)],
};

pub const LIGHT_HIGH_CONTRAST: Palette = Palette {
    background: RGBA::rgb(0xFFFFFF),
    sidebar: RGBA::rgb(0xFFFFFF),
    inset: RGBA::rgb(0xFFFFFF),
    card: RGBA::rgb(0xE7ECF0),
    popover: RGBA::rgb(0xFFFFFF),
    secondary: RGBA::rgb(0xE7ECF0),
    secondary_hover: RGBA::rgb(0xCED5DC),
    hover: RGBA::new(0xACB6C0, 0.2),
    foreground: RGBA::rgb(0x0E1116),
    muted: RGBA::rgb(0x0E1116),
    faint: RGBA::rgb(0x66707B),
    on_emphasis: RGBA::rgb(0xFFFFFF),
    border: RGBA::rgb(0x20252C),
    border_muted: RGBA::rgb(0x88929D),
    border_strong: RGBA::rgb(0x66707B),
    accent: RGBA::rgb(0x0349B4),
    accent_emphasis: RGBA::rgb(0x0349B4),
    success: RGBA::rgb(0x055D20),
    warning: RGBA::rgb(0x744500),
    danger: RGBA::rgb(0xA0111F),
    danger_emphasis: RGBA::rgb(0xA0111F),
    done: RGBA::rgb(0x622CBC),
    agent: RGBA::rgb(0x873800),
    cta: RGBA::rgb(0x055D20),
    cta_hover: RGBA::rgb(0x024C1A),
    cta_pressed: RGBA::rgb(0x024116),
    cta_text: RGBA::rgb(0xFFFFFF),
    add_row: RGBA::rgb(0xE6FFEC),
    add_gutter: RGBA::rgb(0xCCFFD8),
    add_word: RGBA::rgb(0x055D20),
    del_row: RGBA::rgb(0xFFF0EE),
    del_gutter: RGBA::rgb(0xFFD7D5),
    del_word: RGBA::rgb(0xA0111F),
    hunk: RGBA::rgb(0x9CD7FF),
    syn_keyword: RGBA::rgb(0xA0111F),
    syn_string: RGBA::rgb(0x032563),
    syn_constant: RGBA::rgb(0x023B95),
    syn_comment: RGBA::rgb(0x66707B),
    syn_entity: RGBA::rgb(0x622CBC),
    syn_variable: RGBA::rgb(0x702C00),
    lanes: &[RGBA::rgb(0x0349B4), RGBA::rgb(0x971368), RGBA::rgb(0x622CBC), RGBA::rgb(0x873800), RGBA::rgb(0x744500), RGBA::rgb(0x055D20)],
};

pub const LIGHT_COLORBLIND: Palette = Palette {
    background: RGBA::rgb(0xFFFFFF),
    sidebar: RGBA::rgb(0xF6F8FA),
    inset: RGBA::rgb(0xF6F8FA),
    card: RGBA::rgb(0xF6F8FA),
    popover: RGBA::rgb(0xFFFFFF),
    secondary: RGBA::rgb(0xF6F8FA),
    secondary_hover: RGBA::rgb(0xF3F4F6),
    hover: RGBA::new(0xAFB8C1, 0.2),
    foreground: RGBA::rgb(0x24292F),
    muted: RGBA::rgb(0x57606A),
    faint: RGBA::rgb(0x6E7781),
    on_emphasis: RGBA::rgb(0xFFFFFF),
    border: RGBA::rgb(0xD0D7DE),
    border_muted: RGBA::rgb(0xD8DEE4),
    border_strong: RGBA::rgb(0x6E7781),
    accent: RGBA::rgb(0x0969DA),
    accent_emphasis: RGBA::rgb(0x0969DA),
    success: RGBA::rgb(0x0969DA),
    warning: RGBA::rgb(0x9A6700),
    danger: RGBA::rgb(0xB35900),
    danger_emphasis: RGBA::rgb(0xB35900),
    done: RGBA::rgb(0x8250DF),
    agent: RGBA::rgb(0xBF3989),
    cta: RGBA::rgb(0x0969DA),
    cta_hover: RGBA::rgb(0x0967D3),
    cta_pressed: RGBA::rgb(0x0967D3),
    cta_text: RGBA::rgb(0xFFFFFF),
    add_row: RGBA::new(0xDDF4FF, 0.5),
    add_gutter: RGBA::new(0x54AEFF, 0.4),
    add_word: RGBA::new(0x54AEFF, 0.4),
    del_row: RGBA::new(0xFFF5E8, 0.5),
    del_gutter: RGBA::new(0xF79939, 0.4),
    del_word: RGBA::new(0xFFBC6D, 0.5),
    hunk: RGBA::new(0x54AEFF, 0.4),
    syn_keyword: RGBA::rgb(0xB35900),
    syn_string: RGBA::rgb(0x0A3069),
    syn_constant: RGBA::rgb(0x0550AE),
    syn_comment: RGBA::rgb(0x6E7781),
    syn_entity: RGBA::rgb(0x8250DF),
    syn_variable: RGBA::rgb(0x8A4600),
    lanes: &[RGBA::rgb(0x0969DA), RGBA::rgb(0xBF3989), RGBA::rgb(0x8250DF), RGBA::rgb(0xB35900), RGBA::rgb(0x9A6700), RGBA::rgb(0x0969DA)],
};

pub const DARK_CLASSIC: Palette = Palette {
    background: RGBA::rgb(0x24292E),
    sidebar: RGBA::rgb(0x1F2428),
    inset: RGBA::rgb(0x1F2428),
    card: RGBA::rgb(0x2B3036),
    popover: RGBA::rgb(0x2F363D),
    secondary: RGBA::rgb(0x39414A),
    secondary_hover: RGBA::rgb(0x444D56),
    hover: RGBA::rgb(0x39414A),
    foreground: RGBA::rgb(0xE1E4E8),
    muted: RGBA::rgb(0x959DA5),
    faint: RGBA::rgb(0x7D858E),
    on_emphasis: RGBA::rgb(0xFFFFFF),
    border: RGBA::rgb(0x1B1F23),
    border_muted: RGBA::rgb(0x1F2428),
    border_strong: RGBA::rgb(0x444D56),
    accent: RGBA::rgb(0x79B8FF),
    accent_emphasis: RGBA::rgb(0x0366D6),
    success: RGBA::rgb(0x34D058),
    warning: RGBA::rgb(0xF9C513),
    danger: RGBA::rgb(0xEA4A5A),
    danger_emphasis: RGBA::rgb(0xD73A49),
    done: RGBA::rgb(0xB392F0),
    agent: RGBA::rgb(0xF9826C),
    cta: RGBA::rgb(0x176F2C),
    cta_hover: RGBA::rgb(0x22863A),
    cta_pressed: RGBA::rgb(0x165C26),
    cta_text: RGBA::rgb(0xDCFFE4),
    add_row: RGBA::new(0x28A745, 0.16),
    add_gutter: RGBA::new(0x34D058, 0.26),
    add_word: RGBA::new(0x34D058, 0.38),
    del_row: RGBA::new(0xD73A49, 0.17),
    del_gutter: RGBA::new(0xEA4A5A, 0.28),
    del_word: RGBA::new(0xEA4A5A, 0.4),
    hunk: RGBA::new(0x2188FF, 0.12),
    syn_keyword: RGBA::rgb(0xF97583),
    syn_string: RGBA::rgb(0x9ECBFF),
    syn_constant: RGBA::rgb(0x79B8FF),
    syn_comment: RGBA::rgb(0x6A737D),
    syn_entity: RGBA::rgb(0xB392F0),
    syn_variable: RGBA::rgb(0xFFAB70),
    lanes: &[RGBA::rgb(0x79B8FF), RGBA::rgb(0xF692CE), RGBA::rgb(0xB392F0), RGBA::rgb(0xFFAB70), RGBA::rgb(0xFFEA7F), RGBA::rgb(0x85E89D)],
};

#[cfg(test)]
mod tests {
    use super::*;

    /// The forkhand themes hold their colour roles to 4.5:1 wherever the colour is text or a dot a person must see: blue links, the
    /// agent orange, and the three status colours, on both the panel and the raised card.
    #[test]
    fn forkhand_colours_are_legible_on_their_surfaces() {
        for t in [AppTheme::ForkhandDark, AppTheme::ForkhandLight] {
            let p = t.palette();
            let name = t.raw_value();
            for surface in [p.background, p.card] {
                for (role, c) in [
                    ("accent", p.accent),
                    ("agent", p.agent),
                    ("success", p.success),
                    ("warning", p.warning),
                    ("danger", p.danger),
                    ("muted", p.muted),
                    ("faint", p.faint),
                ] {
                    assert!(c.contrast(surface) >= 4.5, "{name}: {role} on {} is {}", surface.css(), c.contrast(surface));
                }
            }
            assert!(p.cta_text.contrast(p.cta) >= 4.5, "{name}: text on the one filled button");
            assert!(p.cta != p.accent_emphasis, "the one filled button is neutral; blue is for selection and for you");
            assert!(p.cta.contrast(p.background) >= 7.0, "{name}: the filled button stands out from the page");
        }
    }

    #[test]
    fn every_theme_is_readable() {
        for t in AppTheme::ALL {
            let p = t.palette();
            let name = t.raw_value();
            // Body text on each surface it sits on, and the quieter text on the window.
            // GitHub Dark Dimmed is low-contrast by design, so the floor is its own: 6 for text, 3.5 for the quieter text.
            for surface in [p.background, p.card, p.sidebar, p.inset] {
                assert!(p.foreground.contrast(surface) >= 6.0, "{name}: text on {}", surface.css());
            }
            assert!(p.muted.contrast(p.background) >= 3.5, "{name}: muted text");
            assert!(p.cta_text.contrast(p.cta) >= 4.0, "{name}: button text");
            assert!(p.lanes.len() >= 6, "{name}: enough series colours");
            assert_eq!(p.background.luminance() < 0.2, t.is_dark(), "{name}");
        }
    }

    #[test]
    fn the_default_is_forkhand_light_and_colourblind_themes_do_not_use_red_and_green() {
        assert_eq!(AppTheme::STANDARD, AppTheme::ForkhandLight);
        assert_eq!(AppTheme::default(), AppTheme::STANDARD);
        let css = |t: AppTheme| t.palette().background.css();
        assert_eq!(css(AppTheme::ForkhandDark), "#0e0e10");
        assert_eq!(AppTheme::ForkhandDark.palette().sidebar.css(), "#09090b", "the canvas the panels float on is darker than a panel");
        assert_eq!(AppTheme::ForkhandLight.palette().cta.css(), "#1f1f1e");
        assert_eq!(AppTheme::ForkhandDark.palette().cta.css(), "#ededf0");
        assert_eq!(css(AppTheme::DarkDefault), "#0d1117");
        assert_eq!(css(AppTheme::DarkDimmed), "#22272e");
        assert_eq!(css(AppTheme::LightDefault), "#ffffff");
        assert_eq!(AppTheme::from_raw_value("nope"), None);
        for t in [AppTheme::DarkColorblind, AppTheme::LightColorblind] {
            let p = t.palette();
            assert!(p.success.blue() > p.success.green(), "{}: added is blue, not green", t.raw_value());
            assert!(p.danger.green() > p.danger.blue(), "{}: removed is orange, not red", t.raw_value());
            assert!(p.agent != p.danger);
        }
        assert!((RGBA::rgb(0xFFFFFF).contrast(RGBA::rgb(0x000000)) - 21.0).abs() < 0.01);
        for t in AppTheme::ALL {
            assert_eq!(serde_json::to_value(t).unwrap(), t.raw_value());
        }
    }
}
