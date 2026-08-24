import AppKit
import Carbon.HIToolbox
import CoreGraphics

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

enum EventEmitterError: LocalizedError {
    case permissionDenied
    case eventCreationFailed
    case pointerUnavailable
    case targetUnavailable
    case secureInputEnabled

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "アクセシビリティが許可されていません。"
        case .eventCreationFailed:
            "送出するイベントを生成できませんでした。"
        case .pointerUnavailable:
            "現在のマウスポインタ位置を取得できませんでした。"
        case .targetUnavailable:
            "固定したキー送出先アプリを確認できませんでした。"
        case .secureInputEnabled:
            "Secure Inputが有効なためキーを送出できません。"
        }
    }
}

@MainActor
final class MacSecureInputChecker: SecureInputChecking {
    var isSecureInputEnabled: Bool {
        IsSecureEventInputEnabled()
    }
}

@MainActor
protocol ApplicationKeyboardPosting: AnyObject {
    func post(
        keyCode: UInt16,
        keyDown: Bool,
        flags: CGEventFlags,
        to processIdentifier: Int32
    ) -> Bool
}

@MainActor
final class SystemApplicationKeyboardPoster: ApplicationKeyboardPosting {
    func post(
        keyCode: UInt16,
        keyDown: Bool,
        flags: CGEventFlags,
        to processIdentifier: Int32
    ) -> Bool {
        guard let event = CGEvent(
            keyboardEventSource: nil,
            virtualKey: CGKeyCode(keyCode),
            keyDown: keyDown
        ) else {
            return false
        }
        event.flags = flags
        event.postToPid(processIdentifier)
        return true
    }
}

@MainActor
final class MacEventEmitter: InputEmitting {
    private let keyboardPoster: ApplicationKeyboardPosting
    private let secureInputChecker: SecureInputChecking
    private let canPostEvents: () -> Bool

    init(
        keyboardPoster: ApplicationKeyboardPosting = SystemApplicationKeyboardPoster(),
        secureInputChecker: SecureInputChecking = MacSecureInputChecker(),
        canPostEvents: @escaping () -> Bool = { CGPreflightPostEventAccess() }
    ) {
        self.keyboardPoster = keyboardPoster
        self.secureInputChecker = secureInputChecker
        self.canPostEvents = canPostEvents
    }

    func emitKeyboard(
        keyCode: UInt16,
        modifiers: KeyModifiers,
        to target: any ApplicationTargetSession
    ) async throws {
        guard canPostEvents() else {
            throw EventEmitterError.permissionDenied
        }
        guard !secureInputChecker.isSecureInputEnabled else {
            throw EventEmitterError.secureInputEnabled
        }
        guard target.isValid else {
            throw EventEmitterError.targetUnavailable
        }
        let processIdentifier = target.processIdentifier
        let flags = modifiers.cgEventFlags
        try postKeyboard(
            keyCode: keyCode,
            keyDown: true,
            flags: flags,
            to: processIdentifier
        )

        var delayError: Error?
        do {
            try await Task.sleep(for: .milliseconds(5))
        } catch {
            delayError = error
        }

        // キャンセルがあっても、押下済みのキーは必ず解放する。
        var releaseError: Error?
        do {
            try postKeyboard(
                keyCode: keyCode,
                keyDown: false,
                flags: flags,
                to: processIdentifier
            )
        } catch {
            releaseError = error
        }
        if let delayError {
            throw delayError
        }
        if let releaseError {
            throw releaseError
        }
    }

    private func postKeyboard(
        keyCode: UInt16,
        keyDown: Bool,
        flags: CGEventFlags,
        to processIdentifier: Int32
    ) throws {
        guard keyboardPoster.post(
            keyCode: keyCode,
            keyDown: keyDown,
            flags: flags,
            to: processIdentifier
        ) else {
            throw EventEmitterError.eventCreationFailed
        }
    }

    func emitMouse(_ action: MouseAction) async throws {
        guard canPostEvents() else {
            throw EventEmitterError.permissionDenied
        }
        guard let pointerEvent = CGEvent(source: nil) else {
            throw EventEmitterError.pointerUnavailable
        }
        let location = pointerEvent.location
        let source = CGEventSource(stateID: .hidSystemState)

        switch action {
        case .leftClick:
            let events = try makeClickEvents(
                source: source,
                location: location,
                downType: .leftMouseDown,
                upType: .leftMouseUp,
                button: .left,
                clickState: 1
            )
            post(events)
        case .rightClick:
            let events = try makeClickEvents(
                source: source,
                location: location,
                downType: .rightMouseDown,
                upType: .rightMouseUp,
                button: .right,
                clickState: 1
            )
            post(events)
        case .leftDoubleClick:
            let first = try makeClickEvents(
                source: source,
                location: location,
                downType: .leftMouseDown,
                upType: .leftMouseUp,
                button: .left,
                clickState: 1
            )
            let second = try makeClickEvents(
                source: source,
                location: location,
                downType: .leftMouseDown,
                upType: .leftMouseUp,
                button: .left,
                clickState: 2
            )
            post(first)
            let delay = min(0.1, max(0.01, NSEvent.doubleClickInterval / 2))
            try await Task.sleep(for: .seconds(delay))
            post(second)
        }
    }

    private func makeClickEvents(
        source: CGEventSource?,
        location: CGPoint,
        downType: CGEventType,
        upType: CGEventType,
        button: CGMouseButton,
        clickState: Int64
    ) throws -> [CGEvent] {
        guard let down = CGEvent(
            mouseEventSource: source,
            mouseType: downType,
            mouseCursorPosition: location,
            mouseButton: button
        ), let up = CGEvent(
            mouseEventSource: source,
            mouseType: upType,
            mouseCursorPosition: location,
            mouseButton: button
        ) else {
            throw EventEmitterError.eventCreationFailed
        }
        down.setIntegerValueField(.mouseEventClickState, value: clickState)
        up.setIntegerValueField(.mouseEventClickState, value: clickState)
        return [down, up]
    }

    private func post(_ events: [CGEvent]) {
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }
}

private extension KeyModifiers {
    var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.command) { flags.insert(.maskCommand) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.shift) { flags.insert(.maskShift) }
        return flags
    }
}
