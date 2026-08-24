import CoreGraphics
import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TKAutoClickerCore
#endif

final class ModelsTests: XCTestCase {
    func testHexColorConversion() {
        let color = SRGBColor(hex: "#12A0FF")
        XCTAssertEqual(color, SRGBColor(red: 0x12, green: 0xA0, blue: 0xFF))
        XCTAssertEqual(color?.hexString, "#12A0FF")
        XCTAssertNil(SRGBColor(hex: "123"))
    }

    func testColorToleranceIncludesBoundary() {
        let target = SRGBColor(red: 100, green: 100, blue: 100)
        XCTAssertTrue(ColorMatcher.matches(
            SRGBColor(red: 95, green: 105, blue: 100),
            target: target,
            tolerance: 5
        ))
        XCTAssertFalse(ColorMatcher.matches(
            SRGBColor(red: 94, green: 100, blue: 100),
            target: target,
            tolerance: 5
        ))
    }

    func testSettingsValidationFindsMissingRequirements() {
        var settings = AppSettings()
        XCTAssertTrue(settings.validationErrors.contains("監視する座標と色を取得してください。"))
        XCTAssertTrue(settings.validationErrors.contains("グローバルなマウスイベント送出に関する注意事項を確認してください。"))

        settings.sampleTarget = makeTarget(color: SRGBColor(red: 1, green: 2, blue: 3))
        settings.mouseGlobalDeliveryAcknowledged = true
        XCTAssertTrue(settings.validationErrors.isEmpty)

        settings.sampleHotKey = settings.toggleHotKey
        XCTAssertTrue(settings.validationErrors.contains("2つのグローバルショートカットは別の組み合わせにしてください。"))
    }

    func testSettingsValidationAllowsHalfSecondInterval() {
        var settings = AppSettings(
            intervalSeconds: 0.5,
            sampleTarget: makeTarget(color: SRGBColor(red: 1, green: 2, blue: 3)),
            mouseGlobalDeliveryAcknowledged: true
        )
        XCTAssertTrue(settings.validationErrors.isEmpty)

        settings.intervalSeconds = 0.49
        XCTAssertTrue(settings.validationErrors.contains("監視間隔は0.5〜60秒で指定してください。"))
    }

    func testSettingsValidationRejectsOutputShortcutCollision() {
        var settings = AppSettings(
            sampleTarget: makeTarget(
                color: SRGBColor(red: 1, green: 2, blue: 3),
                targetApplication: makeApplicationIdentity()
            ),
            outputAction: .keyboard(keyCode: 49, modifiers: []),
            keyboardBackgroundDeliveryAcknowledged: true
        )
        settings.outputAction = .keyboard(
            keyCode: UInt16(settings.toggleHotKey.keyCode),
            modifiers: settings.toggleHotKey.modifiers
        )
        XCTAssertTrue(settings.validationErrors.contains("送出キーと操作用ショートカットは別の組み合わせにしてください。"))

        settings.outputAction = .keyboard(
            keyCode: UInt16(settings.sampleHotKey.keyCode),
            modifiers: settings.sampleHotKey.modifiers
        )
        XCTAssertTrue(settings.validationErrors.contains("送出キーと操作用ショートカットは別の組み合わせにしてください。"))
    }

    func testKeyboardRequiresFixedTargetAndSeparateAcknowledgement() {
        var settings = AppSettings(
            sampleTarget: makeTarget(color: SRGBColor(red: 1, green: 2, blue: 3)),
            outputAction: .keyboard(keyCode: 49, modifiers: [])
        )

        XCTAssertTrue(settings.validationErrors.contains(
            "キー送出先を固定するため、対象アプリを最前面にして座標と色を再取得してください。"
        ))
        XCTAssertTrue(settings.validationErrors.contains(
            "バックグラウンドへのキー送出に関する注意事項を確認してください。"
        ))

        settings.sampleTarget?.targetApplication = makeApplicationIdentity()
        settings.keyboardBackgroundDeliveryAcknowledged = true
        XCTAssertTrue(settings.validationErrors.isEmpty)
    }

    func testMouseDoesNotRequireKeyboardTargetOrKeyboardAcknowledgement() {
        let settings = AppSettings(
            sampleTarget: makeTarget(color: SRGBColor(red: 1, green: 2, blue: 3)),
            mouseGlobalDeliveryAcknowledged: true
        )

        XCTAssertTrue(settings.validationErrors.isEmpty)
    }

    func testPixelColorExtraction() throws {
        let bytes: [UInt8] = [18, 160, 255, 255]
        let data = Data(bytes)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try XCTUnwrap(CGImage(
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        XCTAssertEqual(
            PixelColorExtractor.extractSRGB(from: image),
            SRGBColor(red: 18, green: 160, blue: 255)
        )
    }
}

func makeTarget(
    color: SRGBColor,
    targetApplication: TargetApplicationIdentity? = nil
) -> SampleTarget {
    SampleTarget(
        display: DisplayFingerprint(
            uuid: "TEST-DISPLAY",
            globalFrame: ScreenRect(x: 0, y: 0, width: 100, height: 100),
            pointPixelScale: 2,
            pixelWidth: 200,
            pixelHeight: 200
        ),
        localPoint: ScreenPoint(x: 10, y: 20),
        color: color,
        targetApplication: targetApplication
    )
}

func makeApplicationIdentity() -> TargetApplicationIdentity {
    TargetApplicationIdentity(
        bundleIdentifier: "com.apple.TextEdit",
        bundlePath: "/System/Applications/TextEdit.app",
        displayName: "TextEdit"
    )
}
