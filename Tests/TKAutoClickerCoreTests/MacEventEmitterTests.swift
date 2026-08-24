#if !SWIFT_PACKAGE
import CoreGraphics
import XCTest

@MainActor
private final class MockApplicationKeyboardPoster: ApplicationKeyboardPosting {
    struct PostedEvent: Equatable {
        var keyCode: UInt16
        var keyDown: Bool
        var flags: CGEventFlags = []
        var processIdentifier: Int32
    }

    private(set) var events: [PostedEvent] = []
    var results: [Bool] = []

    func post(
        keyCode: UInt16,
        keyDown: Bool,
        flags: CGEventFlags,
        to processIdentifier: Int32
    ) -> Bool {
        events.append(PostedEvent(
            keyCode: keyCode,
            keyDown: keyDown,
            flags: flags,
            processIdentifier: processIdentifier
        ))
        return results.isEmpty ? true : results.removeFirst()
    }
}

@MainActor
private final class EventEmitterTargetSession: ApplicationTargetSession {
    let identity = TargetApplicationIdentity(
        bundleIdentifier: "com.apple.TextEdit",
        bundlePath: "/System/Applications/TextEdit.app",
        displayName: "TextEdit"
    )
    let processIdentifier: Int32 = 4321
    var isValid = true
}

@MainActor
private final class EventEmitterSecureInputChecker: SecureInputChecking {
    var isSecureInputEnabled = false
}

@MainActor
final class MacEventEmitterTests: XCTestCase {
    func testKeyboardPostsDownAndUpToFixedProcessIdentifier() async throws {
        let poster = MockApplicationKeyboardPoster()
        let checker = EventEmitterSecureInputChecker()
        let target = EventEmitterTargetSession()
        let emitter = MacEventEmitter(
            keyboardPoster: poster,
            secureInputChecker: checker,
            canPostEvents: { true }
        )

        try await emitter.emitKeyboard(
            keyCode: 49,
            modifiers: [.command, .shift],
            to: target
        )

        XCTAssertEqual(poster.events, [
            .init(
                keyCode: 49,
                keyDown: true,
                flags: [.maskCommand, .maskShift],
                processIdentifier: 4321
            ),
            .init(
                keyCode: 49,
                keyDown: false,
                flags: [.maskCommand, .maskShift],
                processIdentifier: 4321
            ),
        ])
    }

    func testKeyboardWithoutModifiersPostsOneDownAndUp() async throws {
        let poster = MockApplicationKeyboardPoster()
        let emitter = MacEventEmitter(
            keyboardPoster: poster,
            secureInputChecker: EventEmitterSecureInputChecker(),
            canPostEvents: { true }
        )
        let target = EventEmitterTargetSession()

        try await emitter.emitKeyboard(keyCode: 49, modifiers: [], to: target)

        XCTAssertEqual(poster.events, [
            .init(keyCode: 49, keyDown: true, processIdentifier: 4321),
            .init(keyCode: 49, keyDown: false, processIdentifier: 4321),
        ])
    }

    func testKeyboardDoesNotPostWhenTargetIsInvalid() async {
        let poster = MockApplicationKeyboardPoster()
        let target = EventEmitterTargetSession()
        target.isValid = false
        let emitter = MacEventEmitter(
            keyboardPoster: poster,
            secureInputChecker: EventEmitterSecureInputChecker(),
            canPostEvents: { true }
        )

        do {
            try await emitter.emitKeyboard(keyCode: 49, modifiers: [], to: target)
            XCTFail("無効な送出先へのキー送出が成功しました。")
        } catch {}
        XCTAssertTrue(poster.events.isEmpty)
    }

    func testKeyboardDoesNotPostWhileSecureInputIsEnabled() async {
        let poster = MockApplicationKeyboardPoster()
        let checker = EventEmitterSecureInputChecker()
        checker.isSecureInputEnabled = true
        let emitter = MacEventEmitter(
            keyboardPoster: poster,
            secureInputChecker: checker,
            canPostEvents: { true }
        )

        do {
            try await emitter.emitKeyboard(
                keyCode: 49,
                modifiers: [],
                to: EventEmitterTargetSession()
            )
            XCTFail("Secure Input有効時のキー送出が成功しました。")
        } catch {}
        XCTAssertTrue(poster.events.isEmpty)
    }

    func testCancellationAfterKeyDownStillPostsKeyUp() async {
        let poster = MockApplicationKeyboardPoster()
        let emitter = MacEventEmitter(
            keyboardPoster: poster,
            secureInputChecker: EventEmitterSecureInputChecker(),
            canPostEvents: { true }
        )
        let task = Task { @MainActor in
            try await emitter.emitKeyboard(
                keyCode: 49,
                modifiers: [],
                to: EventEmitterTargetSession()
            )
        }

        for _ in 0..<200 where poster.events.isEmpty {
            await Task.yield()
        }
        XCTAssertEqual(poster.events, [
            .init(keyCode: 49, keyDown: true, processIdentifier: 4321),
        ])

        task.cancel()
        _ = try? await task.value

        XCTAssertEqual(poster.events, [
            .init(keyCode: 49, keyDown: true, processIdentifier: 4321),
            .init(keyCode: 49, keyDown: false, processIdentifier: 4321),
        ])
    }

    func testKeyboardStopsWhenKeyDownEventCannotBeCreated() async {
        let poster = MockApplicationKeyboardPoster()
        poster.results = [false]
        let emitter = MacEventEmitter(
            keyboardPoster: poster,
            secureInputChecker: EventEmitterSecureInputChecker(),
            canPostEvents: { true }
        )

        do {
            try await emitter.emitKeyboard(
                keyCode: 49,
                modifiers: [.command],
                to: EventEmitterTargetSession()
            )
            XCTFail("送出エラーが返されませんでした。")
        } catch EventEmitterError.eventCreationFailed {
        } catch {
            XCTFail("想定外のエラーです: \(error)")
        }

        XCTAssertEqual(poster.events, [
            .init(
                keyCode: 49,
                keyDown: true,
                flags: .maskCommand,
                processIdentifier: 4321
            ),
        ])
    }
}
#endif
