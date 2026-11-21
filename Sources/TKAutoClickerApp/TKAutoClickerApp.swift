import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

@main
@MainActor
struct TKAutoClickerApp: App {
    @StateObject private var model = AppModel()

    init() {
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    var body: some Scene {
        MenuBarExtra("TK AutoClicker", systemImage: model.menuBarIcon) {
            MenuBarView(model: model)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(model: model)
        }
    }
}
