import SwiftUI

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

@main
@MainActor
struct TKAutoClickerApp: App {
    @StateObject private var model = AppModel()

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
