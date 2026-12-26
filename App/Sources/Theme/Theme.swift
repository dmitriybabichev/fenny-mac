import AppKit
import SwiftUI

/// Asset-free palette with light/dark variants. Monochrome like fenny.app: ink on off-white, off-white
/// on ink, greys in between. Colour only where it carries meaning: green/red status dots and the
/// live-recording dot.
enum Theme {
    static let radiusLarge: CGFloat = 16
    static let radius: CGFloat = 12
    static let radiusSmall: CGFloat = 8

    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.82)
    static let quickSpring = Animation.spring(response: 0.26, dampingFraction: 0.86)
}

extension Color {
    // Surfaces
    static let fennyBackground = Color(light: 0xFAF9F5, dark: 0x141413)
    static let fennySidebar = Color(light: 0xF2F1EC, dark: 0x1B1B1A)
    static let fennySurface = Color(light: 0xFFFFFF, dark: 0x1F1E1D)
    static let fennySurfaceSecondary = Color(light: 0xF0EFEA, dark: 0x2A2A28)
    static let fennySurfaceHover = Color(light: 0xEBEAE4, dark: 0x30302E)

    // «Accent» is ink now: primary buttons, toggles, selection. Inverted in dark mode.
    static let fennyAccent = Color(light: 0x141413, dark: 0xFAF9F5)
    static let fennyAccentStrong = Color(light: 0x3A3936, dark: 0xE0DED6)

    // Text
    static let fennyText = Color(light: 0x141413, dark: 0xFAF9F5)
    /// The fennec mark's orange — the app icon's, the same as the site header (#EC7E4A), in both themes.
    static let fennyFennec = Color(light: 0xEC7E4A, dark: 0xEC7E4A)
    static let fennyTextSecondary = Color(light: 0x6B6A64, dark: 0xA3A198)
    static let fennyTextTertiary = Color(light: 0x9E9C95, dark: 0x75736D)
    static let fennyOnAccent = Color(light: 0xFAF9F5, dark: 0x141413)

    // Lines & status. Success/danger are for small dots and the destructive label only — never fills.
    // «Busy» is a neutral grey: in-progress states (preparing, transcribing) are not alarms.
    static let fennySeparator = Color(light: 0xE6E4DD, dark: 0x30302E)
    static let fennyHairline = Color(light: 0xD3D1CA, dark: 0x4D4C48)
    static let fennySuccess = Color(light: 0x3E9A5B, dark: 0x6CC08A)
    /// Soft green tile behind the privacy icons — the one place green is a fill («safe»).
    static let fennySuccessSoft = Color(light: 0xE6F0E8, dark: 0x2A3A2F)
    static let fennyBusy = Color(light: 0x8A8882, dark: 0x8F8D86)
    static let fennyDanger = Color(light: 0xC9594C, dark: 0xD9736A)
    /// The single live-recording signal (menu status dot, onboarding try-it).
    static let fennyRecording = Color(light: 0xE0483A, dark: 0xF0604F)

    // Charts (Settings › Statistics). Greyscale: activity steps from paper to ink; categories are
    // ink, mid grey, light grey — always shown with a label, never by colour alone.
    static let fennyHeat0 = Color(light: 0xEFEEE9, dark: 0x2A2A28)
    static let fennyHeat1 = Color(light: 0xD6D4CD, dark: 0x45443F)
    static let fennyHeat2 = Color(light: 0xA9A7A0, dark: 0x6F6D67)
    static let fennyHeat3 = Color(light: 0x6B6A64, dark: 0xA9A79F)
    static let fennyHeat4 = Color(light: 0x141413, dark: 0xF2F0E8)
    static let fennyChart1 = Color(light: 0x141413, dark: 0xFAF9F5)
    static let fennyChart2 = Color(light: 0x8A8882, dark: 0x9C9A93)
    static let fennyChart3 = Color(light: 0xC9C7C0, dark: 0x55544F)

    /// Dynamic color resolved per appearance via NSColor's provider.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Typography

extension Font {
    static let fennyTitle = Font.system(size: 22, weight: .semibold, design: .default)
    static let fennyHeadline = Font.system(size: 15, weight: .semibold)
    static let fennyBody = Font.system(size: 13)
    static let fennyBodyMedium = Font.system(size: 13, weight: .medium)
    static let fennyCaption = Font.system(size: 11.5)
    static let fennySectionLabel = Font.system(size: 11, weight: .semibold)
}
