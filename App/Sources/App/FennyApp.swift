import SwiftUI

@main
struct FennyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container = AppContainer.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: container.model, windows: container.windows)
        } label: {
            MenuBarLabel(model: container.model)
        }
        .menuBarExtraStyle(.window)
    }
}
