import Foundation

public enum SettingsLoadResult: Equatable, Sendable {
    case loaded(AppSettings)
    case migrated(AppSettings)
    case defaults
    case corrupted
    case unsupportedVersion(Int)
}

@MainActor
public final class SettingsRepository {
    private let userDefaults: UserDefaults
    private let key: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(userDefaults: UserDefaults = .standard, key: String = "appSettings") {
        self.userDefaults = userDefaults
        self.key = key
    }

    public func load() -> SettingsLoadResult {
        guard let data = userDefaults.data(forKey: key) else {
            return .defaults
        }
        guard let envelope = try? decoder.decode(SettingsSchemaEnvelope.self, from: data) else {
            return .corrupted
        }
        guard envelope.schemaVersion <= AppSettings.currentSchemaVersion else {
            return .unsupportedVersion(envelope.schemaVersion)
        }

        switch envelope.schemaVersion {
        case AppSettings.currentSchemaVersion:
            guard let settings = try? decoder.decode(AppSettings.self, from: data) else {
                return .corrupted
            }
            return .loaded(settings)
        case 2:
            guard let legacy = try? decoder.decode(LegacyAppSettingsV2.self, from: data) else {
                return .corrupted
            }
            let migrated = AppSettings(
                intervalSeconds: Double(legacy.intervalSeconds),
                sampleTarget: legacy.sampleTarget,
                colorTolerance: legacy.colorTolerance,
                outputAction: legacy.outputAction,
                toggleHotKey: legacy.toggleHotKey,
                sampleHotKey: legacy.sampleHotKey,
                keyboardBackgroundDeliveryAcknowledged: legacy.keyboardBackgroundDeliveryAcknowledged,
                mouseGlobalDeliveryAcknowledged: legacy.mouseGlobalDeliveryAcknowledged
            )
            guard save(migrated) else {
                return .corrupted
            }
            return .migrated(migrated)
        case 1:
            guard let legacy = try? decoder.decode(LegacyAppSettingsV1.self, from: data) else {
                return .corrupted
            }
            var migratedTarget = legacy.sampleTarget
            migratedTarget?.targetApplication = nil
            let migrated = AppSettings(
                intervalSeconds: Double(legacy.intervalSeconds),
                sampleTarget: migratedTarget,
                colorTolerance: legacy.colorTolerance,
                outputAction: legacy.outputAction,
                toggleHotKey: legacy.toggleHotKey,
                sampleHotKey: legacy.sampleHotKey,
                keyboardBackgroundDeliveryAcknowledged: false,
                mouseGlobalDeliveryAcknowledged: legacy.globalDeliveryAcknowledged
            )
            guard save(migrated) else {
                return .corrupted
            }
            return .migrated(migrated)
        default:
            return .corrupted
        }
    }

    @discardableResult
    public func save(_ settings: AppSettings) -> Bool {
        guard let data = try? encoder.encode(settings) else {
            return false
        }
        userDefaults.set(data, forKey: key)
        return true
    }

    public func reset() {
        userDefaults.removeObject(forKey: key)
    }
}

private struct SettingsSchemaEnvelope: Decodable {
    var schemaVersion: Int
}

private struct LegacyAppSettingsV1: Decodable {
    var schemaVersion: Int
    var intervalSeconds: Int
    var sampleTarget: SampleTarget?
    var colorTolerance: UInt8
    var outputAction: OutputAction
    var toggleHotKey: HotKey
    var sampleHotKey: HotKey
    var globalDeliveryAcknowledged: Bool
}

private struct LegacyAppSettingsV2: Decodable {
    var schemaVersion: Int
    var intervalSeconds: Int
    var sampleTarget: SampleTarget?
    var colorTolerance: UInt8
    var outputAction: OutputAction
    var toggleHotKey: HotKey
    var sampleHotKey: HotKey
    var keyboardBackgroundDeliveryAcknowledged: Bool
    var mouseGlobalDeliveryAcknowledged: Bool
}
