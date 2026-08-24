import AppKit
import CoreGraphics
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

enum ScreenSamplerError: LocalizedError {
    case permissionDenied
    case displayChanged
    case pointOutsideDisplay
    case unavailableDisplay
    case noImage
    case colorConversionFailed
    case timedOut

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "画面収録が許可されていません。"
        case .displayChanged:
            "ディスプレイ構成が変更されました。座標と色を再取得してください。"
        case .pointOutsideDisplay:
            "監視座標がディスプレイの範囲外です。"
        case .unavailableDisplay:
            "対象ディスプレイを取得できません。"
        case .noImage:
            "画面画像を取得できませんでした。"
        case .colorConversionFailed:
            "取得した色をsRGBへ変換できませんでした。"
        case .timedOut:
            "画面取得がタイムアウトしました。"
        }
    }
}

private final class LatestColorStore: @unchecked Sendable {
    private let lock = NSLock()
    private var latestResult: Result<SRGBColor, Error>?
    private var firstColorContinuation: CheckedContinuation<SRGBColor, Error>?
    private var isFinished = false

    func update(_ color: SRGBColor) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        latestResult = .success(color)
        let continuation = firstColorContinuation
        firstColorContinuation = nil
        lock.unlock()
        continuation?.resume(returning: color)
    }

    func fail(_ error: Error) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        latestResult = .failure(error)
        let continuation = firstColorContinuation
        firstColorContinuation = nil
        lock.unlock()
        continuation?.resume(throwing: error)
    }

    func failIfEmpty(_ error: Error) {
        lock.lock()
        guard !isFinished, latestResult == nil else {
            lock.unlock()
            return
        }
        isFinished = true
        latestResult = .failure(error)
        let continuation = firstColorContinuation
        firstColorContinuation = nil
        lock.unlock()
        continuation?.resume(throwing: error)
    }

    func waitForFirstColor() async throws -> SRGBColor {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let latestResult {
                lock.unlock()
                continuation.resume(with: latestResult)
                return
            }
            firstColorContinuation = continuation
            lock.unlock()
        }
    }

    func currentColor() throws -> SRGBColor {
        lock.lock()
        let result = latestResult
        lock.unlock()
        guard let result else {
            throw ScreenSamplerError.noImage
        }
        return try result.get()
    }

    func cancel() {
        fail(CancellationError())
    }
}

private final class PixelStreamReceiver: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let store: LatestColorStore

    init(store: LatestColorStore) {
        self.store = store
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard outputType == .screen,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let color = Self.extractSRGB(from: pixelBuffer)
        else {
            return
        }
        store.update(color)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        store.fail(error)
    }

    private static func extractSRGB(from pixelBuffer: CVPixelBuffer) -> SRGBColor? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess
        else {
            return nil
        }
        defer {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        }
        guard CVPixelBufferGetBytesPerRow(pixelBuffer) >= 4,
              let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer)
        else {
            return nil
        }
        let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
        return SRGBColor(red: bytes[2], green: bytes[1], blue: bytes[0])
    }
}

@MainActor
final class MacScreenSampler: ScreenSampling {
    private struct CaptureContext {
        let stream: SCStream
        let receiver: PixelStreamReceiver
        let colorStore: LatestColorStore
        let fingerprint: DisplayFingerprint
    }

    private var context: CaptureContext?
    private var generation = 0
    private let sampleHandlerQueue = DispatchQueue(
        label: "com.takatomo.TKAutoClicker.pixel-stream",
        qos: .userInitiated
    )

    func prepare(for target: SampleTarget) async throws {
        invalidate()
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenSamplerError.permissionDenied
        }
        guard let snapshot = DisplayTopology.snapshot(matching: target.display) else {
            throw ScreenSamplerError.displayChanged
        }
        let frame = snapshot.fingerprint.globalFrame
        guard target.localPoint.x >= 0,
              target.localPoint.y >= 0,
              target.localPoint.x < frame.width,
              target.localPoint.y < frame.height
        else {
            throw ScreenSamplerError.pointOutsideDisplay
        }

        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        guard let display = content.displays.first(where: { $0.displayID == snapshot.id }) else {
            throw ScreenSamplerError.unavailableDisplay
        }
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let excludedApplications = content.applications.filter {
            $0.bundleIdentifier == ownBundleIdentifier
        }
        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApplications,
            exceptingWindows: []
        )

        let scale = snapshot.fingerprint.pointPixelScale
        let pixelX = floor(target.localPoint.x * scale)
        let pixelY = floor(target.localPoint.y * scale)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(
            x: pixelX / scale,
            y: pixelY / scale,
            width: 1 / scale,
            height: 1 / scale
        )
        configuration.width = 1
        configuration.height = 1
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.captureDynamicRange = .SDR
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 2

        let colorStore = LatestColorStore()
        let receiver = PixelStreamReceiver(store: colorStore)
        let stream = SCStream(
            filter: filter,
            configuration: configuration,
            delegate: receiver
        )
        try stream.addStreamOutput(
            receiver,
            type: .screen,
            sampleHandlerQueue: sampleHandlerQueue
        )
        let captureContext = CaptureContext(
            stream: stream,
            receiver: receiver,
            colorStore: colorStore,
            fingerprint: target.display
        )
        let expectedGeneration = generation
        context = captureContext

        do {
            try await stream.startCapture()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 5) {
                colorStore.failIfEmpty(ScreenSamplerError.timedOut)
            }
            _ = try await colorStore.waitForFirstColor()
            guard generation == expectedGeneration else {
                throw CancellationError()
            }
        } catch {
            if context?.stream === stream {
                context = nil
                stop(captureContext)
            }
            throw error
        }
    }

    func sample() async throws -> SRGBColor {
        guard let context else {
            throw ScreenSamplerError.unavailableDisplay
        }
        guard DisplayTopology.snapshot(matching: context.fingerprint) != nil else {
            throw ScreenSamplerError.displayChanged
        }

        return try context.colorStore.currentColor()
    }

    func invalidate() {
        generation += 1
        guard let context else { return }
        self.context = nil
        stop(context)
    }

    private func stop(_ context: CaptureContext) {
        context.colorStore.cancel()
        try? context.stream.removeStreamOutput(context.receiver, type: .screen)
        context.stream.stopCapture { _ in }
    }
}
