import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints.prewarmer")

/// Keeps web apps' accessibility trees ready ahead of hint mode.
///
/// Chromium/Electron build their web-content AX tree lazily, ~2 seconds after an
/// assistive client first asks — so a hint mode triggered right after switching
/// to Slack or Chrome can catch only the native chrome. Setting the enable
/// attributes is what starts that build (the set "fails" with an error but still
/// triggers it). Doing so the moment you switch to a web app hides the latency:
/// by the time you reach for the hotkey, the content tree is already built.
@MainActor
final class AXPrewarmer {
    private var warmedPIDs: Set<pid_t> = []

    func start() {
        // No activation notification fires for whatever is already frontmost at
        // launch, so warm it directly, then every app switched to afterward.
        if let app = NSWorkspace.shared.frontmostApplication {
            enableAccessibility(for: app)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil
        )
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        enableAccessibility(for: app)
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        warmedPIDs.remove(app.processIdentifier)
    }

    private func enableAccessibility(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard !warmedPIDs.contains(pid), !AXClient.isOwnProcess(app), pid > 0 else { return }
        warmedPIDs.insert(pid)
        let bundleID = app.bundleIdentifier
        let bundleURL = app.bundleURL
        DispatchQueue.global(qos: .utility).async {
            guard WebApp.isWebBacked(bundleID: bundleID, bundleURL: bundleURL) else { return }
            log.debug("pre-warming \(bundleID ?? "?", privacy: .public)")
            let axApp = AXClient.application(pid: pid)
            AXClient.enableWebAccessibility(for: axApp)
        }
    }
}
