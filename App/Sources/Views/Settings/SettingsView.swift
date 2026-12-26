import Observation
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, insights, vocabulary, history, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "Основное")
        case .insights: String(localized: "Статистика")
        case .vocabulary: String(localized: "Словарь")
        case .history: String(localized: "История")
        case .about: String(localized: "О программе")
        }
    }

    var icon: AppIcon {
        switch self {
        case .general: .line(.sliders)
        case .insights: .line(.chart)
        case .vocabulary: .symbol("character.book.closed")
        case .history: .line(.history)
        case .about: .symbol("info.circle")
        }
    }
}

/// Lets other parts of the app switch the open tab (e.g. the menu → the speech model).
@MainActor
@Observable
final class SettingsSelection {
    static let shared = SettingsSelection()
    var tab: SettingsTab = .general
}

/// Settings window root: custom sidebar + content, warm background throughout.
struct SettingsView: View {
    var model: AppViewModel
    var windows: WindowsController
    var initialTab: SettingsTab = .general
    private var selection = SettingsSelection.shared

    init(model: AppViewModel, windows: WindowsController, initialTab: SettingsTab = .general) {
        self.model = model
        self.windows = windows
        self.initialTab = initialTab
        SettingsSelection.shared.tab = initialTab
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)
                .background(Color.fennySidebar)

            Group {
                if snapshotMode {
                    // ImageRenderer can't render ScrollView children.
                    paddedContent
                } else {
                    ScrollView { paddedContent }
                }
            }
            // minWidth: 0 pins the content column to the space left of the sidebar: content wider
            // than that must never grow the HStack and push the sidebar off the window's edge.
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .background(Color.fennyBackground)
        }
        .ignoresSafeArea()
    }

    @Environment(\.snapshotMode) private var snapshotMode

    private var paddedContent: some View {
        content
            .padding(.horizontal, 32)
            .padding(.top, 44)
            .padding(.bottom, 32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                // Brand mark: the fennec from the app icon (template asset), in the app icon's orange.
                // Same columns as the items below: an 18-pt icon slot, then the title.
                Image("FennecMark")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 15)
                    .frame(width: 18)
                    .foregroundStyle(Color.fennyFennec)
                    .accessibilityHidden(true)
                Text("Fenny")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.fennyText)
            }
            .padding(.horizontal, 10)
            .padding(.top, 48)
            .padding(.bottom, 16)

            ForEach(SettingsTab.allCases) { tab in
                SidebarItem(tab: tab, selected: selection.tab == tab) {
                    // No animation: a springy transaction made the font weight interpolate slowly.
                    selection.tab = tab
                }
            }
            Spacer()
            Text("Версия \(model.appVersion)")
                .font(.fennyCaption)
                .foregroundStyle(Color.fennyTextTertiary)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private var content: some View {
        switch selection.tab {
        case .general: GeneralSettingsView(model: model)
        case .insights: InsightsSettingsView(model: model)
        case .vocabulary: VocabularySettingsView(model: model)
        case .history: HistorySettingsView(model: model)
        case .about: AboutSettingsView(model: model, updater: windows.updater)
        }
    }
}

private struct SidebarItem: View {
    var tab: SettingsTab
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AppIconView(icon: tab.icon, lineSize: 17, symbolSize: 13)
                    .foregroundStyle(selected ? Color.fennyText : Color.fennyTextSecondary)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.fennyText)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusSmall + 1, style: .continuous)
                    .fill(selected ? Color.fennySurfaceHover : Color.fennySurfaceHover.opacity(hovering ? 0.5 : 0))
                    .animation(.easeOut(duration: 0.12), value: selected)
                    .animation(.easeOut(duration: 0.12), value: hovering)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Page title used at the top of every settings tab.
struct PageHeader: View {
    var title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.fennyTitle)
                .foregroundStyle(Color.fennyText)
            if let subtitle {
                Text(subtitle)
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 8)
    }
}
