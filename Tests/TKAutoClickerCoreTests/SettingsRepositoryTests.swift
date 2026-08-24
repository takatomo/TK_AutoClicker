import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TKAutoClickerCore
#endif

@MainActor
final class SettingsRepositoryTests: XCTestCase {
    func testSaveAndLoad() {
        let (defaults, repository, suiteName) = makeRepository()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings()
        settings.intervalSeconds = 0.5
        settings.sampleTarget = makeTarget(
            color: SRGBColor(red: 10, green: 20, blue: 30),
            targetApplication: makeApplicationIdentity()
        )
        settings.keyboardBackgroundDeliveryAcknowledged = true
        settings.mouseGlobalDeliveryAcknowledged = true
        XCTAssertTrue(repository.save(settings))
        XCTAssertEqual(repository.load(), .loaded(settings))
    }

    func testVersion1MouseSettingsAreMigratedWithoutBreakingMouseUse() throws {
        let (defaults, repository, suiteName) = makeRepository()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = LegacySettingsFixture(outputAction: .mouse(.leftClick))
        defaults.set(try JSONEncoder().encode(fixture), forKey: "testSettings")

        guard case let .migrated(settings) = repository.load() else {
            XCTFail("version 1設定が移行されませんでした。")
            return
        }

        XCTAssertEqual(settings.schemaVersion, AppSettings.currentSchemaVersion)
        XCTAssertEqual(settings.intervalSeconds, Double(fixture.intervalSeconds))
        XCTAssertEqual(settings.sampleTarget?.color, fixture.sampleTarget?.color)
        XCTAssertNil(settings.sampleTarget?.targetApplication)
        XCTAssertFalse(settings.keyboardBackgroundDeliveryAcknowledged)
        XCTAssertTrue(settings.mouseGlobalDeliveryAcknowledged)
        XCTAssertTrue(settings.validationErrors.isEmpty)
        XCTAssertEqual(repository.load(), .loaded(settings))
    }

    func testVersion2SettingsMigrateWithoutLosingTargetOrAcknowledgements() throws {
        let (defaults, repository, suiteName) = makeRepository()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = LegacySettingsV2Fixture()
        defaults.set(try JSONEncoder().encode(fixture), forKey: "testSettings")

        guard case let .migrated(settings) = repository.load() else {
            XCTFail("version 2設定が移行されませんでした。")
            return
        }

        XCTAssertEqual(settings.schemaVersion, AppSettings.currentSchemaVersion)
        XCTAssertEqual(settings.intervalSeconds, 1)
        XCTAssertEqual(settings.sampleTarget, fixture.sampleTarget)
        XCTAssertTrue(settings.keyboardBackgroundDeliveryAcknowledged)
        XCTAssertTrue(settings.mouseGlobalDeliveryAcknowledged)
        XCTAssertTrue(settings.validationErrors.isEmpty)
        XCTAssertEqual(repository.load(), .loaded(settings))
    }

    func testVersion1KeyboardSettingsRequireRecaptureAndNewAcknowledgement() throws {
        let (defaults, repository, suiteName) = makeRepository()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let fixture = LegacySettingsFixture(
            outputAction: .keyboard(keyCode: 49, modifiers: [])
        )
        defaults.set(try JSONEncoder().encode(fixture), forKey: "testSettings")

        guard case let .migrated(settings) = repository.load() else {
            XCTFail("version 1設定が移行されませんでした。")
            return
        }

        XCTAssertNil(settings.sampleTarget?.targetApplication)
        XCTAssertFalse(settings.keyboardBackgroundDeliveryAcknowledged)
        XCTAssertTrue(settings.mouseGlobalDeliveryAcknowledged)
        XCTAssertTrue(settings.validationErrors.contains(
            "キー送出先を固定するため、対象アプリを最前面にして座標と色を再取得してください。"
        ))
        XCTAssertTrue(settings.validationErrors.contains(
            "バックグラウンドへのキー送出に関する注意事項を確認してください。"
        ))
    }

    func testCorruptedSettings() {
        let (defaults, repository, suiteName) = makeRepository()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("broken".utf8), forKey: "testSettings")
        XCTAssertEqual(repository.load(), .corrupted)
    }

    func testFutureVersionIsRejected() throws {
        let (defaults, repository, suiteName) = makeRepository()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var settings = AppSettings()
        settings.schemaVersion = AppSettings.currentSchemaVersion + 1
        let data = try JSONEncoder().encode(settings)
        defaults.set(data, forKey: "testSettings")
        XCTAssertEqual(repository.load(), .unsupportedVersion(settings.schemaVersion))
    }

    private func makeRepository() -> (UserDefaults, SettingsRepository, String) {
        let suiteName = "TKAutoClickerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (
            defaults,
            SettingsRepository(userDefaults: defaults, key: "testSettings"),
            suiteName
        )
    }
}

private struct LegacySettingsFixture: Encodable {
    var schemaVersion = 1
    var intervalSeconds = 9
    var sampleTarget: LegacySampleTargetFixture? = LegacySampleTargetFixture()
    var colorTolerance: UInt8 = 5
    var outputAction: OutputAction
    var toggleHotKey = HotKey.defaultToggle
    var sampleHotKey = HotKey.defaultSample
    var globalDeliveryAcknowledged = true
}

private struct LegacySettingsV2Fixture: Encodable {
    var schemaVersion = 2
    var intervalSeconds = 1
    var sampleTarget: SampleTarget? = makeTarget(
        color: SRGBColor(red: 10, green: 20, blue: 30),
        targetApplication: makeApplicationIdentity()
    )
    var colorTolerance: UInt8 = 5
    var outputAction = OutputAction.keyboard(keyCode: 14, modifiers: [])
    var toggleHotKey = HotKey.defaultToggle
    var sampleHotKey = HotKey.defaultSample
    var keyboardBackgroundDeliveryAcknowledged = true
    var mouseGlobalDeliveryAcknowledged = true
}

private struct LegacySampleTargetFixture: Encodable {
    var display = DisplayFingerprint(
        uuid: "TEST-DISPLAY",
        globalFrame: ScreenRect(x: 0, y: 0, width: 100, height: 100),
        pointPixelScale: 2,
        pixelWidth: 200,
        pixelHeight: 200
    )
    var localPoint = ScreenPoint(x: 10, y: 20)
    var color = SRGBColor(red: 10, green: 20, blue: 30)
}
