import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

@MainActor
struct KeyRecorderView: NSViewRepresentable {
    let hotKey: HotKey
    let requiresModifier: Bool
    let onRecord: (HotKey) -> Void

    func makeNSView(context: Context) -> RecorderNSView {
        let view = RecorderNSView()
        view.hotKey = hotKey
        view.requiresModifier = requiresModifier
        view.onRecord = onRecord
        return view
    }

    func updateNSView(_ nsView: RecorderNSView, context: Context) {
        nsView.hotKey = hotKey
        nsView.requiresModifier = requiresModifier
        nsView.onRecord = onRecord
        nsView.needsDisplay = true
    }
}

@MainActor
final class RecorderNSView: NSView {
    var hotKey = HotKey(keyCode: 0, modifiers: [])
    var requiresModifier = false
    var onRecord: ((HotKey) -> Void)?
    private var isRecording = false

    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isRecording ? NSColor.selectedControlColor.withAlphaComponent(0.18) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (isRecording ? NSColor.keyboardFocusIndicatorColor : NSColor.separatorColor).setStroke()
        path.lineWidth = isRecording ? 2 : 1
        path.stroke()

        let text = isRecording ? "キーを入力（Escで取消）" : KeyCodeFormatter.displayName(for: hotKey)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: NSPoint(x: 10, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isRecording = true
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {
            isRecording = false
            window?.makeFirstResponder(nil)
            needsDisplay = true
            return
        }
        let modifiers = KeyModifiers(event.modifierFlags)
        if requiresModifier && modifiers.isEmpty {
            NSSound.beep()
            return
        }
        let candidate = HotKey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        isRecording = false
        window?.makeFirstResponder(nil)
        needsDisplay = true
        onRecord?(candidate)
    }
}

enum KeyCodeFormatter {
    private static let names: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
        51: "Delete", 53: "Esc", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static func displayName(for hotKey: HotKey) -> String {
        hotKey.modifiers.displayName + (names[hotKey.keyCode] ?? "Key \(hotKey.keyCode)")
    }
}

private extension KeyModifiers {
    init(_ eventModifiers: NSEvent.ModifierFlags) {
        var value: KeyModifiers = []
        let flags = eventModifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { value.insert(.command) }
        if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.control) { value.insert(.control) }
        if flags.contains(.shift) { value.insert(.shift) }
        self = value
    }

    var displayName: String {
        var value = ""
        if contains(.control) { value += "⌃" }
        if contains(.option) { value += "⌥" }
        if contains(.shift) { value += "⇧" }
        if contains(.command) { value += "⌘" }
        return value
    }
}
