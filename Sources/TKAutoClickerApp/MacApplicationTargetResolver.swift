import AppKit
import Foundation

#if SWIFT_PACKAGE
import TKAutoClickerCore
#endif

enum ApplicationTargetError: LocalizedError {
    case noFrontmostApplication
    case ownApplication
    case unsupportedApplication
    case applicationNotRunning(String)
    case applicationMoved(String)
    case multipleApplications(String)

    var errorDescription: String? {
        switch self {
        case .noFrontmostApplication:
            "最前面のアプリを確認できませんでした。"
        case .ownApplication:
            "TK AutoClicker自身はキー送出先に指定できません。"
        case .unsupportedApplication:
            "通常のmacOSアプリだけをキー送出先に指定できます。"
        case let .applicationNotRunning(name):
            "固定したアプリ「\(name)」を起動してください。"
        case let .applicationMoved(name):
            "固定したアプリ「\(name)」の場所が変わったため、座標と色を再取得してください。"
        case let .multipleApplications(name):
            "「\(name)」が複数起動しているため、送出先を一意に決められません。"
        }
    }
}

@MainActor
final class MacApplicationTargetSession: ApplicationTargetSession {
    let identity: TargetApplicationIdentity
    let processIdentifier: Int32

    fileprivate let application: NSRunningApplication

    init(application: NSRunningApplication, identity: TargetApplicationIdentity) {
        self.application = application
        self.identity = identity
        processIdentifier = application.processIdentifier
    }

    var isValid: Bool {
        guard processIdentifier > 0,
              !application.isTerminated,
              application.processIdentifier == processIdentifier,
              let current = NSRunningApplication(processIdentifier: processIdentifier),
              current.isEqual(application),
              current.bundleIdentifier == identity.bundleIdentifier,
              let bundleURL = current.bundleURL,
              canonicalBundlePath(bundleURL) == identity.bundlePath
        else {
            return false
        }
        return true
    }
}

@MainActor
final class MacApplicationTargetResolver: ApplicationTargetResolving {
    private(set) var activationGeneration: UInt64 = 0
    private var workspaceTokens: [NSObjectProtocol] = []

    init() {
        let center = NSWorkspace.shared.notificationCenter
        let activationToken = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activationGeneration &+= 1
            }
        }
        workspaceTokens.append(activationToken)

        let terminationToken = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activationGeneration &+= 1
            }
        }
        workspaceTokens.append(terminationToken)
    }

    func captureFrontmost() throws -> any ApplicationTargetSession {
        guard let application = NSWorkspace.shared.frontmostApplication else {
            throw ApplicationTargetError.noFrontmostApplication
        }
        guard application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw ApplicationTargetError.ownApplication
        }
        guard application.activationPolicy == .regular,
              application.processIdentifier > 0,
              !application.isTerminated,
              application.isFinishedLaunching,
              let identity = makeIdentity(for: application)
        else {
            throw ApplicationTargetError.unsupportedApplication
        }
        return MacApplicationTargetSession(application: application, identity: identity)
    }

    func isFrontmost(_ session: any ApplicationTargetSession) -> Bool {
        guard let session = session as? MacApplicationTargetSession,
              session.isValid,
              let current = NSWorkspace.shared.frontmostApplication
        else {
            return false
        }
        return current.isEqual(session.application)
    }

    func resolve(_ identity: TargetApplicationIdentity) throws -> any ApplicationTargetSession {
        let matchingBundle = NSRunningApplication.runningApplications(
            withBundleIdentifier: identity.bundleIdentifier
        ).filter {
            !$0.isTerminated
                && $0.processIdentifier > 0
                && $0.isFinishedLaunching
                && $0.activationPolicy == .regular
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }

        let matchingPath = matchingBundle.filter {
            guard let bundleURL = $0.bundleURL else { return false }
            return canonicalBundlePath(bundleURL) == identity.bundlePath
        }

        if matchingPath.count > 1 {
            throw ApplicationTargetError.multipleApplications(identity.displayName)
        }
        if let application = matchingPath.first {
            return MacApplicationTargetSession(application: application, identity: identity)
        }
        if !matchingBundle.isEmpty {
            throw ApplicationTargetError.applicationMoved(identity.displayName)
        }
        throw ApplicationTargetError.applicationNotRunning(identity.displayName)
    }

    private func makeIdentity(for application: NSRunningApplication) -> TargetApplicationIdentity? {
        guard let bundleIdentifier = application.bundleIdentifier,
              !bundleIdentifier.isEmpty,
              let bundleURL = application.bundleURL,
              bundleURL.isFileURL
        else {
            return nil
        }
        let fallbackName = bundleURL.deletingPathExtension().lastPathComponent
        return TargetApplicationIdentity(
            bundleIdentifier: bundleIdentifier,
            bundlePath: canonicalBundlePath(bundleURL),
            displayName: application.localizedName ?? fallbackName
        )
    }
}

private func canonicalBundlePath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
}
