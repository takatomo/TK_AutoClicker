import AppKit
import CoreGraphics

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

struct DisplaySnapshot {
    let id: CGDirectDisplayID
    let fingerprint: DisplayFingerprint

    func localPoint(for globalPoint: CGPoint) -> ScreenPoint {
        ScreenPoint(
            x: globalPoint.x - fingerprint.globalFrame.x,
            y: globalPoint.y - fingerprint.globalFrame.y
        )
    }
}

@MainActor
enum DisplayTopology {
    static func snapshot(containing globalPoint: CGPoint) -> DisplaySnapshot? {
        snapshots().first { snapshot in
            let frame = snapshot.fingerprint.globalFrame
            return globalPoint.x >= frame.x
                && globalPoint.x < frame.x + frame.width
                && globalPoint.y >= frame.y
                && globalPoint.y < frame.y + frame.height
        }
    }

    static func snapshot(uuid: String) -> DisplaySnapshot? {
        snapshots().first { $0.fingerprint.uuid == uuid }
    }

    static func snapshot(matching fingerprint: DisplayFingerprint) -> DisplaySnapshot? {
        guard let current = snapshot(uuid: fingerprint.uuid),
              current.fingerprint == fingerprint
        else {
            return nil
        }
        return current
    }

    private static func snapshots() -> [DisplaySnapshot] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displayIDs, &count) == .success else {
            return []
        }
        return displayIDs.prefix(Int(count)).compactMap(makeSnapshot)
    }

    private static func makeSnapshot(id: CGDirectDisplayID) -> DisplaySnapshot? {
        guard let displayUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let uuidString = CFUUIDCreateString(kCFAllocatorDefault, displayUUID) as String?
        else {
            return nil
        }

        let bounds = CGDisplayBounds(id)
        let scale = backingScaleFactor(for: id)
        let fingerprint = DisplayFingerprint(
            uuid: uuidString,
            globalFrame: ScreenRect(
                x: bounds.origin.x,
                y: bounds.origin.y,
                width: bounds.width,
                height: bounds.height
            ),
            pointPixelScale: scale,
            pixelWidth: CGDisplayPixelsWide(id),
            pixelHeight: CGDisplayPixelsHigh(id)
        )
        return DisplaySnapshot(id: id, fingerprint: fingerprint)
    }

    private static func backingScaleFactor(for displayID: CGDirectDisplayID) -> Double {
        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        return Double(NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[screenNumberKey] as? NSNumber else {
                return false
            }
            return number.uint32Value == displayID
        }?.backingScaleFactor ?? 1)
    }
}
