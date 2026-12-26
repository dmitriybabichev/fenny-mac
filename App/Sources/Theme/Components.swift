import SwiftUI

// Reusable building blocks shared by settings, onboarding and the menu.

// MARK: - Card

struct CardModifier: ViewModifier {
    var padding: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous)
                    .fill(Color.fennySurface)
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous)
                    .strokeBorder(Color.fennySeparator, lineWidth: scheme == .dark ? 1 : 0.5)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 10, y: 3)
    }
}

extension View {
    func fennyCard(padding: CGFloat = 0) -> some View {
        modifier(CardModifier(padding: padding))
    }
}

/// Section header above a card: small caps-like label + optional detail.
struct SectionLabel: View {
    var title: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.fennySectionLabel)
                .kerning(0.6)
                .foregroundStyle(Color.fennyTextSecondary)
            if let detail {
                Text(detail)
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextTertiary)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// A settings row: title + optional subtitle on the left, control on the right.
struct SettingRow<Control: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyText)
                if let subtitle {
                    Text(subtitle)
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
                .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.fennySeparator)
            .frame(height: 1)
            .padding(.leading, 16)
    }
}

// MARK: - Buttons

struct AccentButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .system(size: 12, weight: .medium) : .fennyBodyMedium)
            .foregroundStyle(Color.fennyOnAccent)
            .padding(.horizontal, compact ? 12 : 18)
            .padding(.vertical, compact ? 6 : 9)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                    .fill(configuration.isPressed ? Color.fennyAccentStrong : Color.fennyAccent)
            )
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Secondary button: a soft neutral fill, no outline. Destructive actions pass
/// `tint: .fennyDanger` — only the label turns red, never the fill.
struct SoftButtonStyle: ButtonStyle {
    var compact = false
    var tint: Color = .fennyText

    func makeBody(configuration: Configuration) -> some View {
        SecondaryButtonBody(configuration: configuration, compact: compact, tint: tint)
    }
}

private struct SecondaryButtonBody: View {
    var configuration: ButtonStyleConfiguration
    var compact: Bool
    var tint: Color
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(compact ? .system(size: 12, weight: .medium) : .fennyBodyMedium)
            .foregroundStyle(tint)
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.vertical, compact ? 6 : 9)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Color.fennySurfaceHover : Color.fennySurfaceSecondary)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Text-only button, secondary actions ("Назад", "Пропустить").
struct GhostButtonStyle: ButtonStyle {
    var tint: Color = .fennyTextSecondary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.fennyBodyMedium)
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                    .fill(Color.fennySurfaceHover.opacity(configuration.isPressed ? 1 : 0))
            )
    }
}

/// Small round icon button (copy, delete). Shows a soft background on hover.
struct IconButtonStyle: ButtonStyle {
    var tint: Color = .fennyTextSecondary
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(hovering ? Color.fennyText : tint)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.fennySurfaceHover.opacity(hovering || configuration.isPressed ? 1 : 0))
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Toggle

/// Compact pill switch (the pre-redesign shape, knob and spring); the on-track is ink.
struct FennyToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(Theme.quickSpring) { configuration.isOn.toggle() }
        } label: {
            HStack {
                configuration.label
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? Color.fennyAccent : Color.fennySurfaceSecondary)
                        .overlay(
                            Capsule().strokeBorder(Color.fennySeparator, lineWidth: configuration.isOn ? 0 : 1)
                        )
                    // White knob; on the ink track it takes the on-ink colour (off-white in light mode,
                    // ink in dark mode, where the track is cream).
                    Circle()
                        .fill(configuration.isOn ? Color.fennyOnAccent : .white)
                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                        .padding(2)
                }
                .frame(width: 36, height: 22)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Segmented picker

/// Soft segmented control. Items are (value, title).
struct SegmentedPicker<Value: Hashable>: View {
    @Binding var selection: Value
    var items: [(Value, String)]
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { value, title in
                let selected = value == selection
                Button {
                    withAnimation(Theme.quickSpring) { selection = value }
                } label: {
                    Text(title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.fennyText : Color.fennyTextSecondary)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.fennySurface)
                                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "segment", in: namespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.fennySurfaceSecondary)
        )
    }
}

// MARK: - Dropdown

/// Pop-up menu in Fenny's style: rounded field with the current value and a chevron.
/// Built on SwiftUI `Menu`, so it stays keyboard- and VoiceOver-accessible.
struct FennyDropdown<Value: Hashable>: View {
    @Binding var selection: Value
    var items: [(Value, String)]
    @State private var hovering = false

    private var currentTitle: String {
        items.first { $0.0 == selection }?.1 ?? ""
    }

    var body: some View {
        Menu {
            ForEach(items, id: \.0) { value, title in
                // A Toggle gets the native menu checkmark (no symbol image needed).
                Toggle(title, isOn: Binding(get: { value == selection }, set: { _ in selection = value }))
            }
        } label: {
            HStack(spacing: 8) {
                Text(currentTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.fennyText)
                    .lineLimit(1)
                FennyIcon(.chevronUpDown, size: 12)
                    .foregroundStyle(Color.fennyTextSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hovering ? Color.fennySurfaceHover : Color.fennySurfaceSecondary)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .accessibilityLabel(currentTitle)
    }
}

/// FennyDropdown for a set: each item toggles; the last selected one can't be turned off.
struct FennyMultiDropdown<Value: Hashable>: View {
    @Binding var selection: [Value]
    var items: [(Value, String)]
    @State private var hovering = false

    /// "English, Español" — and "+2" past two names, so the control stays small.
    private var currentTitle: String {
        let titles = items.filter { selection.contains($0.0) }.map(\.1)
        guard titles.count > 2 else { return titles.joined(separator: ", ") }
        return titles.prefix(2).joined(separator: ", ") + " +\(titles.count - 2)"
    }

    var body: some View {
        Menu {
            ForEach(items, id: \.0) { value, title in
                Toggle(title, isOn: Binding(
                    get: { selection.contains(value) },
                    set: { on in
                        if on {
                            // Keep the items' order, whatever order they were picked in.
                            let picked = Set(selection).union([value])
                            selection = items.map(\.0).filter { picked.contains($0) }
                        } else if selection.count > 1 {
                            selection.removeAll { $0 == value }
                        }
                    }))
            }
        } label: {
            HStack(spacing: 8) {
                Text(currentTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.fennyText)
                    .lineLimit(1)
                FennyIcon(.chevronUpDown, size: 12)
                    .foregroundStyle(Color.fennyTextSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hovering ? Color.fennySurfaceHover : Color.fennySurfaceSecondary)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .accessibilityLabel(currentTitle)
    }
}

// MARK: - Status

struct StatusDot: View {
    var color: Color
    var pulsing = false
    var size: CGFloat = 8
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                if pulsing {
                    Circle()
                        .stroke(color.opacity(pulse ? 0 : 0.6), lineWidth: 2)
                        .scaleEffect(pulse ? 2.2 : 1)
                        .animation(.easeOut(duration: 1.1).repeatForever(autoreverses: false), value: pulse)
                        .onAppear { pulse = true }
                }
            }
    }
}

/// Status label: a small coloured dot + quiet text ("● Разрешено", "● Активна"). No pill.
struct Badge: View {
    var text: String
    /// Dot colour: `.fennySuccess` (allowed/active), `.fennyDanger` (not allowed), or neutral.
    var tint: Color = .fennyTextTertiary

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(color: tint, size: 6)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.fennyTextSecondary)
        }
        .fixedSize()
    }
}

/// Thin ring progress, used for downloads.
struct ProgressRing: View {
    var progress: Double
    var size: CGFloat = 20
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle().stroke(Color.fennySeparator, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(Color.fennyAccent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.2), value: progress)
        }
        .frame(width: size, height: size)
    }
}

/// Icon on a soft rounded fill (no outline) — used for permissions, steps and the privacy lines.
struct IconTile: View {
    var icon: AppIcon
    var tint: Color = .fennyText
    var background: Color = .fennySurfaceSecondary
    var size: CGFloat = 36

    init(icon: FennyIconName, tint: Color = .fennyText, background: Color = .fennySurfaceSecondary, size: CGFloat = 36) {
        self.init(appIcon: .line(icon), tint: tint, background: background, size: size)
    }

    init(appIcon: AppIcon, tint: Color = .fennyText, background: Color = .fennySurfaceSecondary, size: CGFloat = 36) {
        self.icon = appIcon
        self.tint = tint
        self.background = background
        self.size = size
    }

    var body: some View {
        AppIconView(icon: icon, lineSize: size * 0.55, symbolSize: size * 0.42)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(background)
            )
    }
}

/// Key cap illustration ("fn").
struct KeyCap: View {
    var glyph: String
    var size: CGFloat = 52

    var body: some View {
        Text(glyph)
            .font(.system(size: size * 0.34, weight: .medium, design: .rounded))
            .foregroundStyle(Color.fennyText)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(Color.fennySurface)
                    .shadow(color: .black.opacity(0.10), radius: 1, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .strokeBorder(Color.fennySeparator, lineWidth: 1)
            )
    }
}

// MARK: - Link

/// Text link like the site's `.legal a`: ink with a quiet hairline underline that turns ink on hover.
struct InkLink: View {
    var title: String
    var destination: URL
    @State private var hovering = false

    init(_ title: String, destination: URL) {
        self.title = title
        self.destination = destination
    }

    @Environment(\.snapshotMode) private var snapshotMode

    var body: some View {
        if snapshotMode {
            // ImageRenderer draws `Link` as a placeholder.
            Text(title).underline(true, color: .fennyHairline).foregroundStyle(Color.fennyText)
        } else {
            Link(destination: destination) {
                Text(title).underline(true, color: hovering ? .fennyText : .fennyHairline)
            }
            .foregroundStyle(Color.fennyText)
            .onHover { hovering = $0 }
        }
    }
}

// MARK: - Mixed icon

/// A site-style line icon or a classic SF Symbol. A few places keep the SF Symbol they had before the
/// redesign (menu footer rows, Vocabulary and About in the settings sidebar); both render
/// monochrome in the current foreground style.
enum AppIcon: Sendable {
    case line(FennyIconName)
    case symbol(String)
}

struct AppIconView: View {
    var icon: AppIcon
    /// Frame of a line icon.
    var lineSize: CGFloat
    /// Point size of an SF Symbol.
    var symbolSize: CGFloat

    var body: some View {
        switch icon {
        case .line(let name):
            FennyIcon(name, size: lineSize)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: symbolSize, weight: .medium))
                .accessibilityHidden(true)
        }
    }
}
