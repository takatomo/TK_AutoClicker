import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

@MainActor
struct MenuBarView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Text("状態: \(model.stateLabel)")
        if let sample = model.automation.diagnostics.lastSample {
            Text("取得色: \(sample.hexString)")
        }
        if let message = model.statusMessage ?? model.automation.diagnostics.message {
            Text(message)
                .lineLimit(2)
        }

        Divider()

        Button(model.automation.isActive ? "停止" : "開始") {
            Task { await model.toggleAutomation() }
        }

        Text("座標と色の取得: \(KeyCodeFormatter.displayName(for: model.settings.sampleHotKey))")

        SettingsLink {
            Label("設定…", systemImage: "gearshape")
        }
        .disabled(model.automation.isActive)

        Divider()

        Button("TK AutoClickerを終了") {
            model.terminateApplication()
        }
        .keyboardShortcut("q")
    }
}
