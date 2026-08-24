import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: AppSettings
    @Published private(set) var statusMessage: String?
    @Published private(set) var settingsLoadWarning: String?
    @Published private(set) var hotKeyError: String?
    @Published private(set) var hotKeysReady = false

    let automation: AutomationController
    let permissionManager: MacPermissionManager

    private let settingsRepository: SettingsRepository
    private let screenSampler: MacScreenSampler
    private let applicationTargetResolver: MacApplicationTargetResolver
    private let hotKeyManager: HotKeyManager?
    private var notificationTokens: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var hasShutDown = false

    init() {
        let repository = SettingsRepository()
        settingsRepository = repository
        switch repository.load() {
        case let .loaded(loadedSettings):
            settings = loadedSettings
            settingsLoadWarning = nil
        case let .migrated(migratedSettings):
            settings = migratedSettings
            if case .keyboard = migratedSettings.outputAction,
               migratedSettings.sampleTarget?.targetApplication == nil
                   || !migratedSettings.keyboardBackgroundDeliveryAcknowledged
            {
                settingsLoadWarning = "バックグラウンドへのキー送出先を固定するため、座標と色を再取得し、注意事項を再確認してください。"
            } else {
                settingsLoadWarning = nil
            }
        case .defaults:
            settings = AppSettings()
            settingsLoadWarning = nil
        case .corrupted:
            settings = AppSettings()
            settingsLoadWarning = "保存済み設定を読み込めませんでした。必要に応じて設定をリセットしてください。"
        case let .unsupportedVersion(version):
            settings = AppSettings()
            settingsLoadWarning = "新しい形式（version \(version)）の設定は読み込まず、安全な初期状態で起動しました。"
        }

        let sampler = MacScreenSampler()
        let permissions = MacPermissionManager()
        let targetResolver = MacApplicationTargetResolver()
        let secureInputChecker = MacSecureInputChecker()
        screenSampler = sampler
        permissionManager = permissions
        applicationTargetResolver = targetResolver
        automation = AutomationController(
            screenSampler: sampler,
            inputEmitter: MacEventEmitter(secureInputChecker: secureInputChecker),
            permissionChecker: permissions,
            applicationTargetResolver: targetResolver,
            secureInputChecker: secureInputChecker
        )

        do {
            let manager = try HotKeyManager()
            hotKeyManager = manager
            do {
                try manager.registerAll(
                    toggle: settings.toggleHotKey,
                    sample: settings.sampleHotKey
                )
                hotKeysReady = true
            } catch {
                hotKeyError = error.localizedDescription
                hotKeysReady = manager.hasCompleteRegistration
            }
            manager.onToggleAutomation = { [weak self] in
                Task { @MainActor in
                    await self?.toggleAutomation()
                }
            }
            manager.onCaptureSample = { [weak self] in
                Task { @MainActor in
                    await self?.captureCurrentPointAndColor()
                }
            }
        } catch {
            hotKeyManager = nil
            hotKeyError = error.localizedDescription
        }

        automation.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        permissions.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        installSystemObservers()
    }

    var menuBarIcon: String {
        switch automation.state {
        case .stopped:
            "cursorarrow.click"
        case .preparing:
            "hourglass"
        case .running:
            "cursorarrow.rays"
        case .error:
            "exclamationmark.triangle"
        }
    }

    var stateLabel: String {
        switch automation.state {
        case .stopped:
            "停止中"
        case .preparing:
            "準備中"
        case .running:
            "監視中"
        case .error:
            "エラー"
        }
    }

    var canStart: Bool {
        hotKeysReady
            && settings.validationErrors.isEmpty
            && permissionManager.snapshot.isReady(for: settings.outputAction)
            && !automation.isActive
    }

    func toggleAutomation() async {
        if automation.isActive {
            automation.stop()
            statusMessage = "監視を停止しました。"
            return
        }
        guard hotKeysReady else {
            statusMessage = hotKeyError ?? "グローバルショートカットを登録してください。"
            return
        }
        permissionManager.refresh()
        let started = await automation.start(settings: settings)
        if started {
            statusMessage = "監視を開始しました。"
            closeSettingsAndReturnFocus()
        } else if case let .error(message) = automation.state {
            statusMessage = message
        }
    }

    func captureCurrentPointAndColor() async {
        guard !automation.isActive else {
            statusMessage = "監視を停止してから座標と色を取得してください。"
            return
        }
        permissionManager.refresh()
        guard permissionManager.snapshot.canCaptureScreen,
              !permissionManager.snapshot.requiresRestart
        else {
            statusMessage = "画面収録の許可とアプリの再起動を確認してください。"
            return
        }
        guard let cursor = CGEvent(source: nil)?.location,
              let display = DisplayTopology.snapshot(containing: cursor)
        else {
            statusMessage = "現在のマウスポインタ位置を取得できませんでした。"
            return
        }

        let applicationSession: (any ApplicationTargetSession)?
        let activationGeneration: UInt64?
        switch settings.outputAction {
        case .keyboard:
            do {
                activationGeneration = applicationTargetResolver.activationGeneration
                applicationSession = try applicationTargetResolver.captureFrontmost()
            } catch {
                statusMessage = "キー送出先アプリを固定できませんでした: \(error.localizedDescription)"
                return
            }
        case .mouse:
            activationGeneration = nil
            applicationSession = nil
        }

        let provisionalTarget = SampleTarget(
            display: display.fingerprint,
            localPoint: display.localPoint(for: cursor),
            color: SRGBColor(red: 0, green: 0, blue: 0),
            targetApplication: nil
        )
        do {
            try await screenSampler.prepare(for: provisionalTarget)
            let color = try await screenSampler.sample()
            screenSampler.invalidate()
            if let applicationSession, let activationGeneration {
                guard activationGeneration == applicationTargetResolver.activationGeneration,
                      applicationSession.isValid,
                      applicationTargetResolver.isFrontmost(applicationSession)
                else {
                    statusMessage = "取得中に最前面アプリが切り替わったため、設定を変更しませんでした。"
                    return
                }
            }
            settings.sampleTarget = SampleTarget(
                display: provisionalTarget.display,
                localPoint: provisionalTarget.localPoint,
                color: color,
                targetApplication: applicationSession?.identity
            )
            persistSettings()
            if let application = applicationSession?.identity {
                statusMessage = "座標（\(Int(cursor.x)), \(Int(cursor.y))）、色 \(color.hexString)、キー送出先「\(application.displayName)」を取得しました。"
            } else {
                statusMessage = "座標（\(Int(cursor.x)), \(Int(cursor.y))）と色 \(color.hexString) を取得しました。"
            }
        } catch {
            screenSampler.invalidate()
            statusMessage = "座標と色を取得できませんでした: \(error.localizedDescription)"
        }
    }

    func updateInterval(_ value: Double) {
        let clamped = min(60, max(0.5, value))
        settings.intervalSeconds = (clamped * 2).rounded() / 2
        persistSettings()
    }

    func updateTolerance(_ value: Int) {
        settings.colorTolerance = UInt8(clamping: value)
        persistSettings()
    }

    func updateDeliveryAcknowledgement(_ value: Bool) {
        switch settings.outputAction {
        case .keyboard:
            settings.keyboardBackgroundDeliveryAcknowledged = value
        case .mouse:
            settings.mouseGlobalDeliveryAcknowledged = value
        }
        persistSettings()
    }

    func updateTargetColor(_ color: SRGBColor) {
        guard var target = settings.sampleTarget else {
            return
        }
        target.color = color
        settings.sampleTarget = target
        persistSettings()
    }

    func updateOutputAction(_ action: OutputAction) {
        if case let .keyboard(keyCode, modifiers) = action,
           (UInt32(keyCode) == settings.toggleHotKey.keyCode
               && modifiers == settings.toggleHotKey.modifiers)
               || (UInt32(keyCode) == settings.sampleHotKey.keyCode
                   && modifiers == settings.sampleHotKey.modifiers)
        {
            statusMessage = "送出キーと操作用ショートカットは別の組み合わせにしてください。"
            return
        }
        settings.outputAction = action
        if case .keyboard = action,
           settings.sampleTarget?.targetApplication == nil
        {
            statusMessage = "対象アプリを最前面にして、取得用ショートカットで座標と色を再取得してください。"
        } else {
            statusMessage = nil
        }
        persistSettings()
    }

    func updateHotKey(_ purpose: HotKeyPurpose, candidate: HotKey) {
        guard !candidate.modifiers.isEmpty else {
            hotKeyError = HotKeyRegistrationError.invalidHotKey.localizedDescription
            return
        }
        let other = purpose == .toggleAutomation ? settings.sampleHotKey : settings.toggleHotKey
        guard candidate != other else {
            hotKeyError = "2つのグローバルショートカットは別の組み合わせにしてください。"
            return
        }
        if case let .keyboard(keyCode, modifiers) = settings.outputAction,
           UInt32(keyCode) == candidate.keyCode,
           modifiers == candidate.modifiers
        {
            hotKeyError = "送出キーと操作用ショートカットは別の組み合わせにしてください。"
            return
        }
        guard let hotKeyManager else {
            hotKeyError = "ショートカット受信処理を利用できません。"
            return
        }
        do {
            try hotKeyManager.replace(purpose, with: candidate)
            switch purpose {
            case .toggleAutomation:
                settings.toggleHotKey = candidate
            case .captureSample:
                settings.sampleHotKey = candidate
            }
            hotKeysReady = hotKeyManager.hasCompleteRegistration
            hotKeyError = hotKeysReady
                ? nil
                : "開始・停止と取得用の両方のショートカットを登録してください。"
            persistSettings()
        } catch {
            hotKeyError = error.localizedDescription
            hotKeysReady = hotKeyManager.hasCompleteRegistration
        }
    }

    func resetSettings() {
        guard !automation.isActive else {
            return
        }
        let newSettings = AppSettings()
        do {
            try hotKeyManager?.registerAll(
                toggle: newSettings.toggleHotKey,
                sample: newSettings.sampleHotKey
            )
            settings = newSettings
            settingsRepository.reset()
            settingsLoadWarning = nil
            hotKeyError = nil
            hotKeysReady = hotKeyManager != nil
            statusMessage = "設定を初期化しました。"
        } catch {
            hotKeyError = error.localizedDescription
            hotKeysReady = hotKeyManager?.hasCompleteRegistration ?? false
        }
    }

    func applicationDidBecomeActive() {
        permissionManager.refresh()
    }

    func restartApplication() {
        guard permissionManager.prepareRelaunch() else {
            return
        }
        shutdown()
        NSApp.terminate(nil)
    }

    func terminateApplication() {
        shutdown()
        NSApp.terminate(nil)
    }

    func shutdown() {
        guard !hasShutDown else {
            return
        }
        hasShutDown = true
        automation.stop()
        hotKeyManager?.shutdown()
    }

    private func persistSettings() {
        if !settingsRepository.save(settings) {
            statusMessage = "設定を保存できませんでした。"
        }
    }

    private func closeSettingsAndReturnFocus() {
        for window in NSApp.windows where window.isVisible
            && window.styleMask.contains(.titled)
            && window.level == .normal
        {
            window.close()
        }
        NSApp.hide(nil)
    }

    private func installSystemObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let stopNotifications: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in stopNotifications {
            let token = workspaceCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.automation.isActive else { return }
                    self.automation.stop(withError: "システム状態が変化したため監視を停止しました。")
                }
            }
            notificationTokens.append(token)
        }

        let displayToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.automation.isActive {
                    self.automation.stop(withError: "ディスプレイ構成が変化したため監視を停止しました。座標と色を再取得してください。")
                } else {
                    self.statusMessage = "ディスプレイ構成が変化したため、座標と色を再取得してください。"
                }
                self.settings.sampleTarget = nil
                self.persistSettings()
            }
        }
        notificationTokens.append(displayToken)

        let activeToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applicationDidBecomeActive()
            }
        }
        notificationTokens.append(activeToken)

        let applicationTerminationToken = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication
            else {
                return
            }
            let processIdentifier = application.processIdentifier
            Task { @MainActor in
                self?.automation.targetApplicationDidTerminate(
                    processIdentifier: processIdentifier
                )
            }
        }
        notificationTokens.append(applicationTerminationToken)

        let terminationToken = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdown()
            }
        }
        notificationTokens.append(terminationToken)
    }
}
