import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import TKAutoClickerCore
#endif

private enum MockError: LocalizedError {
    case failed

    var errorDescription: String? { "テスト用エラー" }
}

@MainActor
private final class MockScreenSampler: ScreenSampling {
    var samples: [Result<SRGBColor, Error>]
    private(set) var prepareCount = 0
    private(set) var sampleCount = 0
    private(set) var invalidateCount = 0

    init(samples: [Result<SRGBColor, Error>]) {
        self.samples = samples
    }

    func prepare(for target: SampleTarget) async throws {
        prepareCount += 1
    }

    func sample() async throws -> SRGBColor {
        sampleCount += 1
        guard !samples.isEmpty else { throw MockError.failed }
        return try samples.removeFirst().get()
    }

    func invalidate() {
        invalidateCount += 1
    }
}

@MainActor
private final class MockInputEmitter: InputEmitting {
    private(set) var keyboardProcessIdentifiers: [Int32] = []
    private(set) var mouseActions: [MouseAction] = []
    var onMouseAction: (() -> Void)?

    func emitKeyboard(
        keyCode: UInt16,
        modifiers: KeyModifiers,
        to target: any ApplicationTargetSession
    ) async throws {
        keyboardProcessIdentifiers.append(target.processIdentifier)
    }

    func emitMouse(_ action: MouseAction) async throws {
        mouseActions.append(action)
        onMouseAction?()
    }
}

@MainActor
private final class MockPermissionChecker: PermissionChecking {
    var snapshot = PermissionSnapshot(
        canCaptureScreen: true,
        canPostCGEvents: true
    )

    func currentPermissions() -> PermissionSnapshot { snapshot }
}

@MainActor
private final class MockApplicationTargetSession: ApplicationTargetSession {
    let identity: TargetApplicationIdentity
    let processIdentifier: Int32
    var isValid = true

    init(identity: TargetApplicationIdentity = makeApplicationIdentity(), processIdentifier: Int32 = 1234) {
        self.identity = identity
        self.processIdentifier = processIdentifier
    }
}

@MainActor
private final class MockApplicationTargetResolver: ApplicationTargetResolving {
    var activationGeneration: UInt64 = 0
    var session = MockApplicationTargetSession()
    var frontmost = true
    var resolutionError: Error?
    private(set) var resolveCount = 0

    func captureFrontmost() throws -> any ApplicationTargetSession {
        session
    }

    func isFrontmost(_ session: any ApplicationTargetSession) -> Bool {
        frontmost && session.processIdentifier == self.session.processIdentifier
    }

    func resolve(_ identity: TargetApplicationIdentity) throws -> any ApplicationTargetSession {
        resolveCount += 1
        if let resolutionError {
            throw resolutionError
        }
        return session
    }
}

@MainActor
private final class MockSecureInputChecker: SecureInputChecking {
    var isSecureInputEnabled = false
}

@MainActor
private final class ControlledClock: AutomationClocking {
    private struct Waiter {
        let deadline: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private var waiters: [Waiter] = []
    private(set) var now: Duration = .zero
    private(set) var requestedDeadlines: [Duration] = []

    var pendingCount: Int { waiters.count }

    func sleep(until deadline: Duration) async throws {
        requestedDeadlines.append(deadline)
        guard deadline > now else { return }
        try await withCheckedThrowingContinuation { continuation in
            waiters.append(Waiter(deadline: deadline, continuation: continuation))
        }
    }

    func advance() {
        guard let nextDeadline = waiters.map(\.deadline).min() else { return }
        now = nextDeadline
        resumeDueWaiters()
    }

    func elapse(_ duration: Duration) {
        now += duration
        resumeDueWaiters()
    }

    func cancelAll() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    private func resumeDueWaiters() {
        let due = waiters.filter { $0.deadline <= now }
        waiters.removeAll { $0.deadline <= now }
        for waiter in due {
            waiter.continuation.resume()
        }
    }
}

@MainActor
final class AutomationControllerTests: XCTestCase {
    func testMatchingBaselineWaitsForFirstIntervalBeforeEmitting() async {
        let targetColor = SRGBColor(red: 50, green: 60, blue: 70)
        let sampler = MockScreenSampler(samples: [
            .success(targetColor),
            .success(targetColor),
        ])
        let emitter = MockInputEmitter()
        let sleeper = ControlledClock()
        let controller = makeController(sampler: sampler, emitter: emitter, sleeper: sleeper)

        let started = await controller.start(settings: validMouseSettings(targetColor: targetColor))
        XCTAssertTrue(started)
        XCTAssertEqual(controller.state, .running)
        XCTAssertTrue(emitter.mouseActions.isEmpty)

        await waitUntil { sleeper.pendingCount > 0 }
        sleeper.advance()
        await waitUntil { emitter.mouseActions.count == 1 }

        XCTAssertEqual(emitter.mouseActions, [.leftClick])
        controller.stop()
        sleeper.cancelAll()
    }

    func testMouseEmitsAtEveryMatchingInterval() async {
        let targetColor = SRGBColor(red: 100, green: 100, blue: 100)
        let nonMatch = SRGBColor(red: 0, green: 0, blue: 0)
        let sampler = MockScreenSampler(samples: [
            .success(nonMatch),
            .success(targetColor),
            .success(targetColor),
            .success(nonMatch),
            .success(targetColor),
        ])
        let emitter = MockInputEmitter()
        let sleeper = ControlledClock()
        let controller = makeController(sampler: sampler, emitter: emitter, sleeper: sleeper)
        let started = await controller.start(settings: validMouseSettings(targetColor: targetColor))
        XCTAssertTrue(started)

        for expectedSampleCount in 2...5 {
            await waitUntil { sleeper.pendingCount > 0 }
            sleeper.advance()
            await waitUntil { sampler.sampleCount >= expectedSampleCount }
        }

        XCTAssertEqual(emitter.mouseActions, [.leftClick, .leftClick, .leftClick])
        controller.stop()
        sleeper.cancelAll()
    }

    func testHalfSecondIntervalUsesFixedDeadlines() async {
        let targetColor = SRGBColor(red: 20, green: 30, blue: 40)
        let sampler = MockScreenSampler(samples: [
            .success(targetColor),
            .success(targetColor),
            .success(targetColor),
        ])
        let emitter = MockInputEmitter()
        let clock = ControlledClock()
        let controller = makeController(
            sampler: sampler,
            emitter: emitter,
            sleeper: clock
        )
        var settings = validMouseSettings(targetColor: targetColor)
        settings.intervalSeconds = 0.5

        let started = await controller.start(settings: settings)
        XCTAssertTrue(started)
        await waitUntil { clock.pendingCount == 1 }
        XCTAssertEqual(clock.requestedDeadlines, [.milliseconds(500)])

        clock.advance()
        await waitUntil { emitter.mouseActions.count == 1 && clock.pendingCount == 1 }
        XCTAssertEqual(clock.requestedDeadlines.last, .seconds(1))

        clock.advance()
        await waitUntil { emitter.mouseActions.count == 2 && clock.pendingCount == 1 }
        XCTAssertEqual(clock.requestedDeadlines.last, .milliseconds(1_500))

        controller.stop()
        clock.cancelAll()
    }

    func testLateIterationSkipsMissedDeadlineWithoutBursting() async {
        let targetColor = SRGBColor(red: 20, green: 30, blue: 40)
        let sampler = MockScreenSampler(samples: [
            .success(targetColor),
            .success(targetColor),
        ])
        let emitter = MockInputEmitter()
        let clock = ControlledClock()
        emitter.onMouseAction = {
            clock.elapse(.milliseconds(800))
        }
        let controller = makeController(
            sampler: sampler,
            emitter: emitter,
            sleeper: clock
        )
        var settings = validMouseSettings(targetColor: targetColor)
        settings.intervalSeconds = 0.5

        let started = await controller.start(settings: settings)
        XCTAssertTrue(started)
        await waitUntil { clock.pendingCount == 1 }
        clock.advance()
        await waitUntil { emitter.mouseActions.count == 1 && clock.pendingCount == 1 }

        XCTAssertEqual(clock.now, .milliseconds(1_300))
        XCTAssertEqual(clock.requestedDeadlines.last, .milliseconds(1_800))
        XCTAssertEqual(emitter.mouseActions, [.leftClick])

        controller.stop()
        clock.cancelAll()
    }

    func testStopsWhenPermissionIsRevoked() async {
        let targetColor = SRGBColor(red: 1, green: 2, blue: 3)
        let sampler = MockScreenSampler(samples: [.success(targetColor)])
        let emitter = MockInputEmitter()
        let permissions = MockPermissionChecker()
        let sleeper = ControlledClock()
        let controller = makeController(
            sampler: sampler,
            emitter: emitter,
            permissions: permissions,
            sleeper: sleeper
        )
        let started = await controller.start(settings: validMouseSettings(targetColor: targetColor))
        XCTAssertTrue(started)
        permissions.snapshot.canPostCGEvents = false
        await waitUntil { sleeper.pendingCount > 0 }
        sleeper.advance()
        await waitUntil { controller.state.isError }

        XCTAssertTrue(emitter.mouseActions.isEmpty)
        sleeper.cancelAll()
    }

    func testKeyboardRequiresCoreGraphicsPostEventPermission() async {
        let color = SRGBColor(red: 12, green: 34, blue: 56)
        let sampler = MockScreenSampler(samples: [.success(color)])
        let permissions = MockPermissionChecker()
        permissions.snapshot.canPostCGEvents = false
        let controller = makeController(
            sampler: sampler,
            permissions: permissions
        )

        let started = await controller.start(settings: validKeyboardSettings(targetColor: color))

        XCTAssertFalse(started)
        XCTAssertTrue(controller.state.isError)
        XCTAssertEqual(sampler.prepareCount, 0)
    }

    func testKeyboardResolvesOnceAndEmitsToFixedProcess() async {
        let targetColor = SRGBColor(red: 12, green: 34, blue: 56)
        let nonMatch = SRGBColor(red: 0, green: 0, blue: 0)
        let sampler = MockScreenSampler(samples: [.success(nonMatch), .success(targetColor)])
        let emitter = MockInputEmitter()
        let resolver = MockApplicationTargetResolver()
        let sleeper = ControlledClock()
        let controller = makeController(
            sampler: sampler,
            emitter: emitter,
            resolver: resolver,
            sleeper: sleeper
        )

        let started = await controller.start(settings: validKeyboardSettings(targetColor: targetColor))
        XCTAssertTrue(started)
        XCTAssertEqual(resolver.resolveCount, 1)
        XCTAssertEqual(controller.activeKeyboardTargetProcessIdentifier, resolver.session.processIdentifier)

        await waitUntil { sleeper.pendingCount > 0 }
        sleeper.advance()
        await waitUntil { emitter.keyboardProcessIdentifiers.count == 1 }

        XCTAssertEqual(emitter.keyboardProcessIdentifiers, [resolver.session.processIdentifier])
        XCTAssertEqual(resolver.resolveCount, 1)
        XCTAssertEqual(controller.diagnostics.lastKeyboardTarget, resolver.session.identity)
        controller.stop()
        sleeper.cancelAll()
    }

    func testKeyboardStopsIfFixedProcessBecomesInvalid() async {
        let color = SRGBColor(red: 1, green: 1, blue: 1)
        let sampler = MockScreenSampler(samples: [.success(color)])
        let emitter = MockInputEmitter()
        let resolver = MockApplicationTargetResolver()
        let sleeper = ControlledClock()
        let controller = makeController(
            sampler: sampler,
            emitter: emitter,
            resolver: resolver,
            sleeper: sleeper
        )

        let started = await controller.start(settings: validKeyboardSettings(targetColor: color))
        XCTAssertTrue(started)
        resolver.session.isValid = false
        await waitUntil { sleeper.pendingCount > 0 }
        sleeper.advance()
        await waitUntil { controller.state.isError }

        XCTAssertTrue(emitter.keyboardProcessIdentifiers.isEmpty)
        XCTAssertNil(controller.activeKeyboardTargetProcessIdentifier)
        sleeper.cancelAll()
    }

    func testKeyboardDoesNotStartWhileSecureInputIsEnabled() async {
        let color = SRGBColor(red: 1, green: 2, blue: 3)
        let sampler = MockScreenSampler(samples: [.success(color)])
        let resolver = MockApplicationTargetResolver()
        let secureInput = MockSecureInputChecker()
        secureInput.isSecureInputEnabled = true
        let controller = makeController(
            sampler: sampler,
            resolver: resolver,
            secureInput: secureInput
        )

        let started = await controller.start(settings: validKeyboardSettings(targetColor: color))
        XCTAssertFalse(started)
        XCTAssertEqual(resolver.resolveCount, 0)
        XCTAssertTrue(controller.state.isError)
    }

    func testKeyboardStopsWhenSecureInputBecomesEnabled() async {
        let color = SRGBColor(red: 1, green: 2, blue: 3)
        let sampler = MockScreenSampler(samples: [.success(color)])
        let emitter = MockInputEmitter()
        let secureInput = MockSecureInputChecker()
        let sleeper = ControlledClock()
        let controller = makeController(
            sampler: sampler,
            emitter: emitter,
            secureInput: secureInput,
            sleeper: sleeper
        )

        let started = await controller.start(settings: validKeyboardSettings(targetColor: color))
        XCTAssertTrue(started)
        secureInput.isSecureInputEnabled = true
        await waitUntil { sleeper.pendingCount > 0 }
        sleeper.advance()
        await waitUntil { controller.state.isError }

        XCTAssertTrue(emitter.keyboardProcessIdentifiers.isEmpty)
        sleeper.cancelAll()
    }

    func testTargetTerminationNotificationStopsKeyboardRun() async {
        let color = SRGBColor(red: 4, green: 5, blue: 6)
        let sampler = MockScreenSampler(samples: [.success(color)])
        let resolver = MockApplicationTargetResolver()
        let sleeper = ControlledClock()
        let controller = makeController(sampler: sampler, resolver: resolver, sleeper: sleeper)

        let started = await controller.start(settings: validKeyboardSettings(targetColor: color))
        XCTAssertTrue(started)
        controller.targetApplicationDidTerminate(
            processIdentifier: resolver.session.processIdentifier
        )

        XCTAssertTrue(controller.state.isError)
        XCTAssertNil(controller.activeKeyboardTargetProcessIdentifier)
        sleeper.cancelAll()
    }

    func testMouseDoesNotUseTargetResolverOrSecureInput() async {
        let color = SRGBColor(red: 7, green: 8, blue: 9)
        let sampler = MockScreenSampler(samples: [.success(color)])
        let resolver = MockApplicationTargetResolver()
        resolver.resolutionError = MockError.failed
        let secureInput = MockSecureInputChecker()
        secureInput.isSecureInputEnabled = true
        let sleeper = ControlledClock()
        let controller = makeController(
            sampler: sampler,
            resolver: resolver,
            secureInput: secureInput,
            sleeper: sleeper
        )

        let started = await controller.start(settings: validMouseSettings(targetColor: color))
        XCTAssertTrue(started)
        XCTAssertEqual(resolver.resolveCount, 0)
        controller.stop()
        sleeper.cancelAll()
    }

    private func makeController(
        sampler: MockScreenSampler,
        emitter: MockInputEmitter = MockInputEmitter(),
        permissions: MockPermissionChecker = MockPermissionChecker(),
        resolver: MockApplicationTargetResolver = MockApplicationTargetResolver(),
        secureInput: MockSecureInputChecker = MockSecureInputChecker(),
        sleeper: ControlledClock = ControlledClock()
    ) -> AutomationController {
        AutomationController(
            screenSampler: sampler,
            inputEmitter: emitter,
            permissionChecker: permissions,
            applicationTargetResolver: resolver,
            secureInputChecker: secureInput,
            clock: sleeper
        )
    }

    private func validMouseSettings(targetColor: SRGBColor) -> AppSettings {
        AppSettings(
            sampleTarget: makeTarget(color: targetColor),
            mouseGlobalDeliveryAcknowledged: true
        )
    }

    private func validKeyboardSettings(targetColor: SRGBColor) -> AppSettings {
        AppSettings(
            sampleTarget: makeTarget(
                color: targetColor,
                targetApplication: makeApplicationIdentity()
            ),
            outputAction: .keyboard(keyCode: 49, modifiers: []),
            keyboardBackgroundDeliveryAcknowledged: true
        )
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("非同期処理が規定回数内に完了しませんでした。")
    }
}

private extension AutomationRunState {
    var isError: Bool {
        if case .error = self { return true }
        return false
    }
}
