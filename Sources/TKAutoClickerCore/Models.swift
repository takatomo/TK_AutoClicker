import Foundation

public struct SRGBColor: Codable, Equatable, Hashable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init?(hex: String) {
        let normalized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard normalized.count == 6, let value = UInt32(normalized, radix: 16) else {
            return nil
        }
        self.init(
            red: UInt8((value >> 16) & 0xFF),
            green: UInt8((value >> 8) & 0xFF),
            blue: UInt8(value & 0xFF)
        )
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }
}

public struct ScreenPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ScreenRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct DisplayFingerprint: Codable, Equatable, Hashable, Sendable {
    public var uuid: String
    public var globalFrame: ScreenRect
    public var pointPixelScale: Double
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(
        uuid: String,
        globalFrame: ScreenRect,
        pointPixelScale: Double,
        pixelWidth: Int,
        pixelHeight: Int
    ) {
        self.uuid = uuid
        self.globalFrame = globalFrame
        self.pointPixelScale = pointPixelScale
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct TargetApplicationIdentity: Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var bundlePath: String
    public var displayName: String

    public init(bundleIdentifier: String, bundlePath: String, displayName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.displayName = displayName
    }
}

public struct SampleTarget: Codable, Equatable, Hashable, Sendable {
    public var display: DisplayFingerprint
    public var localPoint: ScreenPoint
    public var color: SRGBColor
    public var targetApplication: TargetApplicationIdentity?

    public init(
        display: DisplayFingerprint,
        localPoint: ScreenPoint,
        color: SRGBColor,
        targetApplication: TargetApplicationIdentity? = nil
    ) {
        self.display = display
        self.localPoint = localPoint
        self.color = color
        self.targetApplication = targetApplication
    }

    public var globalPoint: ScreenPoint {
        ScreenPoint(
            x: display.globalFrame.x + localPoint.x,
            y: display.globalFrame.y + localPoint.y
        )
    }
}

public struct KeyModifiers: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let control = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)
}

public struct HotKey: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: KeyModifiers

    public init(keyCode: UInt32, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let defaultToggle = HotKey(
        keyCode: 15,
        modifiers: [.control, .option, .command]
    )
    public static let defaultSample = HotKey(
        keyCode: 8,
        modifiers: [.control, .option, .command]
    )
}

public enum MouseAction: String, Codable, CaseIterable, Equatable, Sendable {
    case leftClick
    case leftDoubleClick
    case rightClick
}

public enum OutputAction: Codable, Equatable, Sendable {
    case keyboard(keyCode: UInt16, modifiers: KeyModifiers)
    case mouse(MouseAction)
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 3

    public var schemaVersion: Int
    public var intervalSeconds: Double
    public var sampleTarget: SampleTarget?
    public var colorTolerance: UInt8
    public var outputAction: OutputAction
    public var toggleHotKey: HotKey
    public var sampleHotKey: HotKey
    public var keyboardBackgroundDeliveryAcknowledged: Bool
    public var mouseGlobalDeliveryAcknowledged: Bool

    public init(
        schemaVersion: Int = AppSettings.currentSchemaVersion,
        intervalSeconds: Double = 3,
        sampleTarget: SampleTarget? = nil,
        colorTolerance: UInt8 = 5,
        outputAction: OutputAction = .mouse(.leftClick),
        toggleHotKey: HotKey = .defaultToggle,
        sampleHotKey: HotKey = .defaultSample,
        keyboardBackgroundDeliveryAcknowledged: Bool = false,
        mouseGlobalDeliveryAcknowledged: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.intervalSeconds = intervalSeconds
        self.sampleTarget = sampleTarget
        self.colorTolerance = colorTolerance
        self.outputAction = outputAction
        self.toggleHotKey = toggleHotKey
        self.sampleHotKey = sampleHotKey
        self.keyboardBackgroundDeliveryAcknowledged = keyboardBackgroundDeliveryAcknowledged
        self.mouseGlobalDeliveryAcknowledged = mouseGlobalDeliveryAcknowledged
    }

    public var validationErrors: [String] {
        var errors: [String] = []
        if !intervalSeconds.isFinite || !(0.5...60).contains(intervalSeconds) {
            errors.append("監視間隔は0.5〜60秒で指定してください。")
        }
        if sampleTarget == nil {
            errors.append("監視する座標と色を取得してください。")
        }
        if toggleHotKey.modifiers.isEmpty || sampleHotKey.modifiers.isEmpty {
            errors.append("グローバルショートカットには修飾キーが必要です。")
        }
        if toggleHotKey == sampleHotKey {
            errors.append("2つのグローバルショートカットは別の組み合わせにしてください。")
        }
        if case let .keyboard(keyCode, modifiers) = outputAction,
           (UInt32(keyCode) == toggleHotKey.keyCode
               && modifiers == toggleHotKey.modifiers)
               || (UInt32(keyCode) == sampleHotKey.keyCode
                   && modifiers == sampleHotKey.modifiers)
        {
            errors.append("送出キーと操作用ショートカットは別の組み合わせにしてください。")
        }
        switch outputAction {
        case .keyboard:
            if sampleTarget?.targetApplication == nil {
                errors.append("キー送出先を固定するため、対象アプリを最前面にして座標と色を再取得してください。")
            }
            if !keyboardBackgroundDeliveryAcknowledged {
                errors.append("バックグラウンドへのキー送出に関する注意事項を確認してください。")
            }
        case .mouse:
            if !mouseGlobalDeliveryAcknowledged {
                errors.append("グローバルなマウスイベント送出に関する注意事項を確認してください。")
            }
        }
        return errors
    }
}
