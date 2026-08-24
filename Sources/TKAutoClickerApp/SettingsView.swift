import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

private enum OutputKind: String, CaseIterable, Identifiable {
    case keyboard
    case mouse

    var id: Self { self }

    var title: String {
        switch self {
        case .keyboard: "キー"
        case .mouse: "マウス"
        }
    }
}

@MainActor
struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            statusSection
            permissionSection
            sampleSection
            outputSection
            shortcutSection
            safetySection

            Section {
                HStack {
                    Button("設定を初期化", role: .destructive) {
                        model.resetSettings()
                    }
                    .disabled(model.automation.isActive)

                    Spacer()

                    Button(model.automation.isActive ? "停止" : "開始") {
                        Task { await model.toggleAutomation() }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 590, height: 760)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            model.applicationDidBecomeActive()
        }
    }

    private var statusSection: some View {
        Section("状態") {
            LabeledContent("実行状態") {
                Text(model.stateLabel)
            }
            if let message = model.statusMessage ?? model.automation.diagnostics.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let warning = model.settingsLoadWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let error = model.hotKeyError {
                Label(error, systemImage: "keyboard.badge.exclamationmark")
                    .foregroundStyle(.red)
            }
            if let sample = model.automation.diagnostics.lastSample {
                LabeledContent("直近の取得色", value: sample.hexString)
            }
            if let attemptedAt = model.automation.diagnostics.lastEventAttempt {
                LabeledContent("直近の送出試行") {
                    Text(attemptedAt, style: .time)
                }
            }
            if let application = model.automation.diagnostics.lastKeyboardTarget {
                LabeledContent("直近のキー送出先", value: application.displayName)
            }
        }
    }

    private var permissionSection: some View {
        Section("権限") {
            permissionRow(
                title: "画面収録",
                isGranted: model.permissionManager.snapshot.canCaptureScreen,
                buttonTitle: "許可を確認"
            ) {
                model.permissionManager.requestScreenCapture()
            }
            permissionRow(
                title: "アクセシビリティ",
                isGranted: model.permissionManager.snapshot.canSend(model.settings.outputAction),
                buttonTitle: "許可を確認"
            ) {
                model.permissionManager.requestEventAccess()
            }
            if model.permissionManager.snapshot.requiresRestart {
                HStack {
                    Label("画面収録の許可を反映するには再起動が必要です。", systemImage: "arrow.clockwise")
                    Spacer()
                    Button("再起動") {
                        model.restartApplication()
                    }
                }
            }
            if let message = model.permissionManager.statusMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sampleSection: some View {
        Section("監視する座標と色") {
            if let target = model.settings.sampleTarget {
                LabeledContent("グローバル座標") {
                    Text("x: \(target.globalPoint.x, format: .number.precision(.fractionLength(0))) / y: \(target.globalPoint.y, format: .number.precision(.fractionLength(0)))")
                        .monospacedDigit()
                }
                LabeledContent("ディスプレイ") {
                    Text(target.display.uuid)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                ColorPicker("指定色（\(target.color.hexString)）", selection: targetColorBinding)

                if case .keyboard = model.settings.outputAction {
                    if let application = target.targetApplication {
                        LabeledContent("キー送出先") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(application.displayName)
                                Text(application.bundleIdentifier)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Label(
                            "キー送出先が未設定です。対象アプリを最前面にして再取得してください。",
                            systemImage: "exclamationmark.triangle"
                        )
                        .foregroundStyle(.orange)
                    }
                }
            } else {
                Text("取得用ショートカットで監視する座標と色を設定してください。")
                    .foregroundStyle(.secondary)
            }

            Text(sampleInstruction)
                .font(.callout)
                .foregroundStyle(.secondary)

            Stepper(
                "監視間隔: \(formattedInterval)秒",
                value: intervalBinding,
                in: 0.5...60,
                step: 0.5
            )
            Stepper(
                "RGB許容差: \(model.settings.colorTolerance)",
                value: toleranceBinding,
                in: 0...255
            )
        }
        .disabled(model.automation.isActive)
    }

    private var outputSection: some View {
        Section("送出するイベント") {
            Picker("種類", selection: outputKindBinding) {
                ForEach(OutputKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            switch model.settings.outputAction {
            case let .keyboard(keyCode, modifiers):
                LabeledContent("送出キー") {
                    KeyRecorderView(
                        hotKey: HotKey(keyCode: UInt32(keyCode), modifiers: modifiers),
                        requiresModifier: false
                    ) { candidate in
                        guard candidate.keyCode <= UInt16.max else { return }
                        model.updateOutputAction(
                            .keyboard(
                                keyCode: UInt16(candidate.keyCode),
                                modifiers: candidate.modifiers
                            )
                        )
                    }
                    .frame(width: 210, height: 30)
                }
            case .mouse:
                Picker("マウス操作", selection: mouseActionBinding) {
                    Text("左クリック").tag(MouseAction.leftClick)
                    Text("左ダブルクリック").tag(MouseAction.leftDoubleClick)
                    Text("右クリック").tag(MouseAction.rightClick)
                }
            }
        }
        .disabled(model.automation.isActive)
    }

    private var shortcutSection: some View {
        Section("グローバルショートカット") {
            LabeledContent("開始・停止") {
                KeyRecorderView(
                    hotKey: model.settings.toggleHotKey,
                    requiresModifier: true
                ) { candidate in
                    model.updateHotKey(.toggleAutomation, candidate: candidate)
                }
                .frame(width: 210, height: 30)
            }
            LabeledContent("座標と色の取得") {
                KeyRecorderView(
                    hotKey: model.settings.sampleHotKey,
                    requiresModifier: true
                ) { candidate in
                    model.updateHotKey(.captureSample, candidate: candidate)
                }
                .frame(width: 210, height: 30)
            }
            Text("欄をクリックしてからキーを入力します。Escで変更を取り消します。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(model.automation.isActive)
    }

    private var safetySection: some View {
        Section("安全上の注意") {
            switch model.settings.outputAction {
            case .keyboard:
                Toggle(isOn: acknowledgementBinding) {
                    Text("固定したアプリへ、最前面へ切り替えずにキーイベントを送出することを確認しました。")
                }
                Text("受信側アプリがバックグラウンドのキーイベントを無視する場合があります。Secure Inputが有効な間は開始せず、監視中に有効になった場合は停止します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .mouse:
                Toggle(isOn: acknowledgementBinding) {
                    Text("マウスイベントはポインタ直下へグローバルに送出され、別のアプリを操作する可能性があることを確認しました。")
                }
                Text("CGEventは受信側が処理したか確認できません。保護された画面では送出が期待どおりに動作しない場合があります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(model.automation.isActive)
    }

    private func permissionRow(
        title: String,
        isGranted: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Label(
                title,
                systemImage: isGranted ? "checkmark.circle.fill" : "xmark.circle.fill"
            )
            .foregroundStyle(isGranted ? .green : .red)
            Spacer()
            Button(buttonTitle, action: action)
        }
    }

    private var intervalBinding: Binding<Double> {
        Binding(
            get: { model.settings.intervalSeconds },
            set: { model.updateInterval($0) }
        )
    }

    private var formattedInterval: String {
        let interval = model.settings.intervalSeconds
        if interval == interval.rounded() {
            return String(Int(interval))
        }
        return String(format: "%.1f", interval)
    }

    private var toleranceBinding: Binding<Int> {
        Binding(
            get: { Int(model.settings.colorTolerance) },
            set: { model.updateTolerance($0) }
        )
    }

    private var acknowledgementBinding: Binding<Bool> {
        Binding(
            get: {
                switch model.settings.outputAction {
                case .keyboard:
                    model.settings.keyboardBackgroundDeliveryAcknowledged
                case .mouse:
                    model.settings.mouseGlobalDeliveryAcknowledged
                }
            },
            set: { model.updateDeliveryAcknowledgement($0) }
        )
    }

    private var sampleInstruction: String {
        let hotKey = KeyCodeFormatter.displayName(for: model.settings.sampleHotKey)
        return switch model.settings.outputAction {
        case .keyboard:
            "送出先にするアプリを最前面にし、監視位置へポインタを移動して \(hotKey) を押します。"
        case .mouse:
            "監視位置へポインタを移動して \(hotKey) を押します。"
        }
    }

    private var targetColorBinding: Binding<Color> {
        Binding(
            get: {
                guard let color = model.settings.sampleTarget?.color else {
                    return .black
                }
                return Color(
                    red: Double(color.red) / 255,
                    green: Double(color.green) / 255,
                    blue: Double(color.blue) / 255
                )
            },
            set: { color in
                guard let srgb = NSColor(color).usingColorSpace(.sRGB) else {
                    return
                }
                model.updateTargetColor(
                    SRGBColor(
                        red: UInt8(clamping: Int((srgb.redComponent * 255).rounded())),
                        green: UInt8(clamping: Int((srgb.greenComponent * 255).rounded())),
                        blue: UInt8(clamping: Int((srgb.blueComponent * 255).rounded()))
                    )
                )
            }
        )
    }

    private var outputKindBinding: Binding<OutputKind> {
        Binding(
            get: {
                switch model.settings.outputAction {
                case .keyboard: .keyboard
                case .mouse: .mouse
                }
            },
            set: { kind in
                switch kind {
                case .keyboard:
                    model.updateOutputAction(.keyboard(keyCode: 49, modifiers: []))
                case .mouse:
                    model.updateOutputAction(.mouse(.leftClick))
                }
            }
        )
    }

    private var mouseActionBinding: Binding<MouseAction> {
        Binding(
            get: {
                if case let .mouse(action) = model.settings.outputAction {
                    return action
                }
                return .leftClick
            },
            set: { model.updateOutputAction(.mouse($0)) }
        )
    }
}
