import AppKit
import SwiftUI

/// Onboarding looks like fenny.app: one dark palette (the site has no light theme), flat fills, cream
/// primary button, serif titles. No gradients or shadows; the only glow is the soft halo behind the
/// final step's plain line icons (`HaloIcon`), like the site's benefit icons. Black and white only: the «accent»
/// is cream ink; green/red are kept for small status dots, red for the live-recording dot. Tokens mirror
/// the fenny.app stylesheet.
enum Site {
    static let canvas = Color(hex: 0x141413)
    static let surface = Color(hex: 0x262624)
    static let surface2 = Color(hex: 0x30302E)
    /// Pressed state of the soft secondary fill.
    static let surface3 = Color(hex: 0x3A3937)
    static let line = Color(hex: 0x30302E)
    static let lineStrong = Color(hex: 0x4D4C48)
    static let fg = Color(hex: 0xFAF9F5)
    static let fg2 = Color(hex: 0xE8E6DC)
    static let muted = Color(hex: 0xA3A198)
    static let subtle = Color(hex: 0x8F8D86)
    static let invert = Color(hex: 0xFAF9F5)
    static let invertHover = Color(hex: 0xE8E6DC)
    static let onInvert = Color(hex: 0x141413)
    static let accent = Color(hex: 0xFAF9F5)
    static let success = Color(hex: 0x6CC08A)
    static let busy = Color(hex: 0xA3A198)
    static let danger = Color(hex: 0xD9736A)
    static let recording = Color(hex: 0xF0604F)
    static let keySide = Color(hex: 0x0C0C0B)

    /// Titles: serif like the site's headings (New York stands in for Source Serif).
    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .serif) }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

/// Cream button with dark text — the site's «Скачать».
struct SitePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Site.onInvert)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Site.invertHover : Site.invert)
            )
            .contentShape(Rectangle())
    }
}

/// Quiet soft-filled button on the dark canvas, no outline.
struct SiteSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Site.fg)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Site.surface3 : Site.surface2)
            )
            .contentShape(Rectangle())
    }
}

/// Text-only button (Назад, Позже).
struct SiteGhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Site.fg : Site.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
    }
}

extension View {
    /// Flat card: surface fill, one hairline, no shadow.
    func siteCard(radius: CGFloat = 14) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Site.surface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Site.line, lineWidth: 1))
    }
}
