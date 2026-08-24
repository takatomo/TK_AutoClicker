import Combine
import Foundation

public struct PermissionSnapshot: Equatable, Sendable {
    public var canCaptureScreen: Bool
    public var canPostCGEvents: Bool
    public var requiresRestart: Bool

    public init(
        canCaptureScreen: Bool,
        canPostCGEvents: Bool,
        requiresRestart: Bool = false
    ) {
        self.canCaptureScreen = canCaptureScreen
        self.canPostCGEvents = canPostCGEvents
        self.requiresRestart = requiresRestart
    }

    public func canSend(_ outputAction: OutputAction) -> Bool {
        canPostCGEvents
    }

    public func isReady(for outputAction: OutputAction) -> Bool {
        canCaptureScreen && canSend(outputAction) && !requiresRestart
    }
}

@MainActor
public protocol ScreenSampling: AnyObject {
    func prepare(for target: SampleTarget) async throws
    func sample() async throws -> SRGBColor
    func invalidate()
}

@MainActor
public protocol ApplicationTargetSession: AnyObject {
    var identity: TargetApplicationIdentity { get }
    var processIdentifier: Int32 { get }
    var isValid: Bool { get }
}

@MainActor
public protocol ApplicationTargetResolving: AnyObject {
    var activationGeneration: UInt64 { get }

    func captureFrontmost() throws -> any ApplicationTargetSession
    func isFrontmost(_ session: any ApplicationTargetSession) -> Bool
    func resolve(_ identity: TargetApplicationIdentity) throws -> any ApplicationTargetSession
}

@MainActor
public protocol SecureInputChecking: AnyObject {
    var isSecureInputEnabled: Bool { get }
}

@MainActor
public protocol InputEmitting: AnyObject {
    func emitKeyboard(
        keyCode: UInt16,
        modifiers: KeyModifiers,
        to target: any ApplicationTargetSession
    ) async throws
    func emitMouse(_ action: MouseAction) async throws
}

@MainActor
public protocol PermissionChecking: AnyObject {
    func currentPermissions() -> PermissionSnapshot
}

@MainActor
public protocol AutomationClocking: AnyObject {
    var now: Duration { get }
    func sleep(until deadline: Duration) async throws
}

@MainActor
public final class SystemAutomationClock: AutomationClocking {
    private let clock: ContinuousClock
    private let origin: ContinuousClock.Instant

    public init() {
        let clock = ContinuousClock()
        self.clock = clock
        origin = clock.now
    }

    public var now: Duration {
        origin.duration(to: clock.now)
    }

    public func sleep(until deadline: Duration) async throws {
        guard deadline > now else { return }
        try await clock.sleep(until: origin.advanced(by: deadline))
    }
}

public enum AutomationRunState: Equatable, Sendable {
    case stopped
    case preparing
    case running
    case error(String)
}

public struct AutomationDiagnostics: Equatable, Sendable {
    public var lastSample: SRGBColor?
    public var lastSampleMatches: Bool?
    public var lastEventAttempt: Date?
    public var lastKeyboardTarget: TargetApplicationIdentity?
    public var message: String?

    public init(
        lastSample: SRGBColor? = nil,
        lastSampleMatches: Bool? = nil,
        lastEventAttempt: Date? = nil,
        lastKeyboardTarget: TargetApplicationIdentity? = nil,
        message: String? = nil
    ) {
        self.lastSample = lastSample
        self.lastSampleMatches = lastSampleMatches
        self.lastEventAttempt = lastEventAttempt
        self.lastKeyboardTarget = lastKeyboardTarget
        self.message = message
    }
}

@MainActor
public final class AutomationController: ObservableObject {
    @Published public private(set) var state: AutomationRunState = .stopped
    @Published public private(set) var diagnostics = AutomationDiagnostics()

    private let screenSampler: ScreenSampling
    private let inputEmitter: InputEmitting
    private let permissionChecker: PermissionChecking
    private let applicationTargetResolver: ApplicationTargetResolving
    private let secureInputChecker: SecureInputChecking
    private let clock: AutomationClocking
    private var loopTask: Task<Void, Never>?
    private var generation = 0
    private var activeKeyboardTarget: (any ApplicationTargetSession)?

    public init(
        screenSampler: ScreenSampling,
        inputEmitter: InputEmitting,
        permissionChecker: PermissionChecking,
        applicationTargetResolver: ApplicationTargetResolving,
        secureInputChecker: SecureInputChecking,
        clock: AutomationClocking? = nil
    ) {
        self.screenSampler = screenSampler
        self.inputEmitter = inputEmitter
        self.permissionChecker = permissionChecker
        self.applicationTargetResolver = applicationTargetResolver
        self.secureInputChecker = secureInputChecker
        self.clock = clock ?? SystemAutomationClock()
    }

    public var isActive: Bool {
        state == .preparing || state == .running
    }

    public var activeKeyboardTargetProcessIdentifier: Int32? {
        activeKeyboardTarget?.processIdentifier
    }

    @discardableResult
    public func start(settings: AppSettings) async -> Bool {
        guard !isActive else {
            return true
        }
        guard settings.validationErrors.isEmpty else {
            state = .error(settings.validationErrors.joined(separator: "\n"))
            return false
        }
        guard permissionChecker.currentPermissions().isReady(for: settings.outputAction) else {
            state = .error("画面収録とアクセシビリティの許可を確認してください。")
            return false
        }
        guard let target = settings.sampleTarget else {
            state = .error("監視する座標と色を取得してください。")
            return false
        }

        let keyboardTarget: (any ApplicationTargetSession)?
        switch settings.outputAction {
        case .keyboard:
            guard !secureInputChecker.isSecureInputEnabled else {
                state = .error("Secure Inputが有効なため、キー送出を開始できません。")
                return false
            }
            guard let identity = target.targetApplication else {
                state = .error("キー送出先を固定するため、対象アプリを最前面にして座標と色を再取得してください。")
                return false
            }
            do {
                let resolved = try applicationTargetResolver.resolve(identity)
                guard resolved.isValid else {
                    state = .error("固定したキー送出先アプリを確認できませんでした。")
                    return false
                }
                keyboardTarget = resolved
            } catch {
                state = .error("固定したキー送出先アプリを確認できませんでした: \(error.localizedDescription)")
                return false
            }
        case .mouse:
            keyboardTarget = nil
        }

        generation += 1
        let currentGeneration = generation
        loopTask?.cancel()
        loopTask = nil
        activeKeyboardTarget = keyboardTarget
        diagnostics = AutomationDiagnostics(message: "基準色を取得しています。")
        state = .preparing

        do {
            try await screenSampler.prepare(for: target)
            let baseline = try await screenSampler.sample()
            guard generation == currentGeneration, state == .preparing else {
                return false
            }
            if let keyboardTarget {
                guard !secureInputChecker.isSecureInputEnabled else {
                    fail("Secure Inputが有効になったため監視を停止しました。")
                    return false
                }
                guard keyboardTarget.isValid else {
                    fail("固定したキー送出先アプリが終了または再起動したため監視を停止しました。")
                    return false
                }
            }
            let baselineMatches = ColorMatcher.matches(
                baseline,
                target: target.color,
                tolerance: settings.colorTolerance
            )
            diagnostics = AutomationDiagnostics(
                lastSample: baseline,
                lastSampleMatches: baselineMatches,
                message: "監視中"
            )
            state = .running
            loopTask = Task { [weak self] in
                await self?.runLoop(
                    settings: settings,
                    generation: currentGeneration,
                    keyboardTarget: keyboardTarget
                )
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            fail("画面の取得を開始できませんでした: \(error.localizedDescription)")
            return false
        }
    }

    public func stop() {
        generation += 1
        loopTask?.cancel()
        loopTask = nil
        screenSampler.invalidate()
        activeKeyboardTarget = nil
        state = .stopped
        diagnostics.message = "停止しました。"
    }

    public func stop(withError message: String) {
        fail(message)
    }

    public func targetApplicationDidTerminate(processIdentifier: Int32) {
        guard isActive,
              activeKeyboardTarget?.processIdentifier == processIdentifier
        else {
            return
        }
        fail("固定したキー送出先アプリが終了したため監視を停止しました。")
    }

    private func runLoop(
        settings: AppSettings,
        generation expectedGeneration: Int,
        keyboardTarget: (any ApplicationTargetSession)?
    ) async {
        guard let target = settings.sampleTarget else {
            fail("監視する座標と色がありません。")
            return
        }
        let interval = Duration.seconds(settings.intervalSeconds)
        var nextDeadline = clock.now + interval

        while !Task.isCancelled, generation == expectedGeneration {
            do {
                try await clock.sleep(until: nextDeadline)
                try Task.checkCancellation()
                guard generation == expectedGeneration else { return }
                guard permissionChecker.currentPermissions().isReady(for: settings.outputAction) else {
                    fail("必要な権限が取り消されたため停止しました。")
                    return
                }
                if let keyboardTarget {
                    guard !secureInputChecker.isSecureInputEnabled else {
                        fail("Secure Inputが有効になったため監視を停止しました。")
                        return
                    }
                    guard keyboardTarget.isValid else {
                        fail("固定したキー送出先アプリが終了または再起動したため監視を停止しました。")
                        return
                    }
                }

                let sample = try await screenSampler.sample()
                guard generation == expectedGeneration else { return }
                let isMatch = ColorMatcher.matches(
                    sample,
                    target: target.color,
                    tolerance: settings.colorTolerance
                )
                diagnostics.lastSample = sample
                diagnostics.lastSampleMatches = isMatch
                diagnostics.message = isMatch ? "指定色と一致しています。" : "監視中"

                if isMatch {
                    guard permissionChecker.currentPermissions().isReady(for: settings.outputAction) else {
                        fail("送出直前に権限が取り消されたため停止しました。")
                        return
                    }
                    switch settings.outputAction {
                    case let .keyboard(keyCode, modifiers):
                        guard let keyboardTarget else {
                            fail("固定したキー送出先アプリがありません。")
                            return
                        }
                        guard !secureInputChecker.isSecureInputEnabled else {
                            fail("Secure Inputが有効になったため監視を停止しました。")
                            return
                        }
                        guard keyboardTarget.isValid else {
                            fail("固定したキー送出先アプリが終了または再起動したため監視を停止しました。")
                            return
                        }
                        try await inputEmitter.emitKeyboard(
                            keyCode: keyCode,
                            modifiers: modifiers,
                            to: keyboardTarget
                        )
                        diagnostics.lastKeyboardTarget = keyboardTarget.identity
                    case let .mouse(mouseAction):
                        try await inputEmitter.emitMouse(mouseAction)
                    }
                    diagnostics.lastEventAttempt = Date()
                    diagnostics.message = "イベントの送出を試行しました。"
                }

                let followingDeadline = nextDeadline + interval
                nextDeadline = followingDeadline <= clock.now
                    ? clock.now + interval
                    : followingDeadline
            } catch is CancellationError {
                return
            } catch {
                fail("監視中にエラーが発生したため停止しました: \(error.localizedDescription)")
                return
            }
        }
    }

    private func fail(_ message: String) {
        generation += 1
        loopTask?.cancel()
        loopTask = nil
        screenSampler.invalidate()
        activeKeyboardTarget = nil
        diagnostics.message = message
        state = .error(message)
    }
}
