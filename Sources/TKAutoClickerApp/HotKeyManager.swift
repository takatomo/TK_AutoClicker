import Carbon.HIToolbox
import Foundation

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

enum HotKeyPurpose: UInt32, CaseIterable {
    case toggleAutomation = 1
    case captureSample = 2
}

enum HotKeyRegistrationError: LocalizedError {
    case invalidHotKey
    case duplicateHotKeys
    case installationFailed(OSStatus)
    case registrationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidHotKey:
            "グローバルショートカットには修飾キーと通常キーが必要です。"
        case .duplicateHotKeys:
            "2つのグローバルショートカットは別の組み合わせにしてください。"
        case let .installationFailed(status):
            "ショートカット受信処理を開始できませんでした（\(status)）。"
        case let .registrationFailed(status):
            "ショートカットを登録できませんでした（\(status)）。別の組み合わせを選んでください。"
        }
    }
}

private let hotKeyEventHandler: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }
    var eventHotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &eventHotKeyID
    )
    guard status == noErr else {
        return status
    }
    let registeredID = eventHotKeyID.id
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        manager.handle(registeredID: registeredID)
    }
    return noErr
}

@MainActor
final class HotKeyManager {
    private struct Registration {
        let id: UInt32
        let hotKey: HotKey
        let reference: EventHotKeyRef
    }

    private static let signature: OSType = 0x544B4143 // TKAC

    var onToggleAutomation: (() -> Void)?
    var onCaptureSample: (() -> Void)?

    var hasCompleteRegistration: Bool {
        registrations.count == HotKeyPurpose.allCases.count
    }

    private var eventHandler: EventHandlerRef?
    private var registrations: [HotKeyPurpose: Registration] = [:]
    private var purposesByID: [UInt32: HotKeyPurpose] = [:]
    private var nextID: UInt32 = 100

    init() throws {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyEventHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        guard status == noErr else {
            throw HotKeyRegistrationError.installationFailed(status)
        }
    }

    func registerAll(toggle: HotKey, sample: HotKey) throws {
        guard !toggle.modifiers.isEmpty, !sample.modifiers.isEmpty else {
            throw HotKeyRegistrationError.invalidHotKey
        }
        guard toggle != sample else {
            throw HotKeyRegistrationError.duplicateHotKeys
        }

        let previousHotKeys = registrations.mapValues(\.hotKey)
        unregisterAll()
        do {
            let toggleCandidate = try makeRegistration(toggle, purpose: .toggleAutomation)
            commit(toggleCandidate, purpose: .toggleAutomation)
            let sampleCandidate = try makeRegistration(sample, purpose: .captureSample)
            commit(sampleCandidate, purpose: .captureSample)
        } catch {
            unregisterAll()
            restore(previousHotKeys)
            throw error
        }
    }

    func replace(_ purpose: HotKeyPurpose, with hotKey: HotKey) throws {
        if registrations[purpose]?.hotKey == hotKey {
            return
        }
        let candidate = try makeRegistration(hotKey, purpose: purpose)
        commit(candidate, purpose: purpose)
    }

    func handle(registeredID: UInt32) {
        guard let purpose = purposesByID[registeredID] else {
            return
        }
        switch purpose {
        case .toggleAutomation:
            onToggleAutomation?()
        case .captureSample:
            onCaptureSample?()
        }
    }

    func shutdown() {
        unregisterAll()
        onToggleAutomation = nil
        onCaptureSample = nil
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    private func makeRegistration(_ hotKey: HotKey, purpose: HotKeyPurpose) throws -> Registration {
        guard !hotKey.modifiers.isEmpty else {
            throw HotKeyRegistrationError.invalidHotKey
        }
        let id = nextID
        nextID += 1
        var reference: EventHotKeyRef?
        let eventID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            hotKey.keyCode,
            hotKey.modifiers.carbonModifiers,
            eventID,
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &reference
        )
        guard status == noErr, let reference else {
            throw HotKeyRegistrationError.registrationFailed(status)
        }
        purposesByID[id] = purpose
        return Registration(id: id, hotKey: hotKey, reference: reference)
    }

    private func commit(_ candidate: Registration, purpose: HotKeyPurpose) {
        if let previous = registrations[purpose] {
            UnregisterEventHotKey(previous.reference)
            purposesByID.removeValue(forKey: previous.id)
        }
        registrations[purpose] = candidate
        purposesByID[candidate.id] = purpose
    }

    private func unregisterAll() {
        for registration in registrations.values {
            UnregisterEventHotKey(registration.reference)
        }
        registrations.removeAll()
        purposesByID.removeAll()
    }

    private func restore(_ hotKeys: [HotKeyPurpose: HotKey]) {
        for purpose in HotKeyPurpose.allCases {
            guard let hotKey = hotKeys[purpose],
                  let registration = try? makeRegistration(hotKey, purpose: purpose)
            else {
                continue
            }
            commit(registration, purpose: purpose)
        }
    }
}

private extension KeyModifiers {
    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if contains(.command) { value |= UInt32(cmdKey) }
        if contains(.option) { value |= UInt32(optionKey) }
        if contains(.control) { value |= UInt32(controlKey) }
        if contains(.shift) { value |= UInt32(shiftKey) }
        return value
    }
}
