import AppKit
import Combine
import CoreGraphics

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

@MainActor
final class MacPermissionManager: ObservableObject, PermissionChecking {
    @Published private(set) var snapshot = PermissionSnapshot(
        canCaptureScreen: false,
        canPostCGEvents: false
    )
    @Published private(set) var statusMessage: String?

    init() {
        refresh()
    }

    func currentPermissions() -> PermissionSnapshot {
        refresh()
        return snapshot
    }

    func refresh() {
        snapshot.canCaptureScreen = CGPreflightScreenCaptureAccess()
        snapshot.canPostCGEvents = CGPreflightPostEventAccess()
    }

    func requestScreenCapture() {
        let wasGranted = CGPreflightScreenCaptureAccess()
        let isGranted = CGRequestScreenCaptureAccess()
        snapshot.canCaptureScreen = isGranted || CGPreflightScreenCaptureAccess()
        if !wasGranted && snapshot.canCaptureScreen {
            snapshot.requiresRestart = true
            statusMessage = "画面収録の許可を反映するため、アプリを再起動してください。"
        } else if !snapshot.canCaptureScreen {
            openPrivacyPane(anchor: "Privacy_ScreenCapture")
        }
    }

    func requestEventAccess() {
        snapshot.canPostCGEvents = CGRequestPostEventAccess()
            || CGPreflightPostEventAccess()
        if !snapshot.canPostCGEvents {
            openPrivacyPane(anchor: "Privacy_Accessibility")
        }
    }

    func prepareRelaunch() -> Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            statusMessage = "Xcodeからアプリとして起動した後に再起動してください。"
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open -n \"$2\"",
            "TKAutoClickerRestart",
            String(ProcessInfo.processInfo.processIdentifier),
            Bundle.main.bundleURL.path,
        ]
        do {
            try process.run()
            return true
        } catch {
            statusMessage = "アプリの再起動を準備できませんでした: \(error.localizedDescription)"
            return false
        }
    }

    private func openPrivacyPane(anchor: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
