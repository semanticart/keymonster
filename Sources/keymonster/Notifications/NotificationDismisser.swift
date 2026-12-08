import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "notifications")

/// The live edge of notification dismissal: reads Notification Center's
/// accessibility tree and hands it to `NotificationDismissal`.
enum NotificationDismisser {
    static let bundleID = "com.apple.notificationcenterui"

    /// Read once off the main thread: the loctable is large and fixed for the
    /// life of the process.
    private static let dismissNames = DismissNames.localized()

    /// Notification Center is a busy system agent; bound how long a single AX
    /// call may block.
    private static let messagingTimeout: Float = 1

    /// Dismisses every notification currently on screen — banners, and stacks
    /// in the open Notification Center. Does nothing without Accessibility
    /// permission or when there are no notifications.
    @MainActor
    static func dismissAll() {
        guard let pid = notificationCenterPID() else { return }
        Task.detached(priority: .userInitiated) {
            let (tree, windows) = liveTree(pid: pid)
            let dismissed = NotificationDismissal.dismissAll(in: tree, roots: windows, names: dismissNames)
            log.info("dismissed \(dismissed) notification(s)")
        }
    }

    #if DEBUG
    /// What `dismissAll` would press right now, without pressing it: one
    /// `subrole → action` line per target. For checking the live walk against
    /// real notifications (which a test shouldn't clear).
    @MainActor
    static func describeTargets() -> [String] {
        guard let pid = notificationCenterPID() else {
            return ["ERROR: Notification Center unreachable"]
        }
        let (tree, windows) = liveTree(pid: pid)
        return NotificationDismissal.targets(in: tree, roots: windows, names: dismissNames).map {
            "\(tree.subrole(of: $0.element) ?? "?") → \(NotificationDismissal.displayName(of: $0.action) ?? "?")"
        }
    }
    #endif

    @MainActor
    private static func notificationCenterPID() -> pid_t? {
        guard Paster.isTrusted else {
            log.info("dismiss notifications: Accessibility not granted")
            return nil
        }
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleID
        }) else {
            log.info("dismiss notifications: Notification Center not running")
            return nil
        }
        return app.processIdentifier
    }

    private static func liveTree(pid: pid_t) -> (tree: LiveNotificationTree, windows: [AXUIElement]) {
        let axApp = AXClient.application(pid: pid, timeout: messagingTimeout)
        // Windows only: the app element's children also include its menu bar,
        // whose Apple menu is hundreds of items with nothing to dismiss.
        let windows = AXClient.children(
            of: axApp, attribute: kAXWindowsAttribute as String, timeout: messagingTimeout
        )
        return (LiveNotificationTree(timeout: messagingTimeout), windows)
    }
}

/// The live accessibility tree. Not isolated: the AX calls are plain C, and
/// keeping the conformance free of an actor lets tests and callers use it anywhere.
private struct LiveNotificationTree: NotificationTree {
    let timeout: Float

    func children(of element: AXUIElement) -> [AXUIElement] {
        AXClient.children(of: element, timeout: timeout)
    }

    func subrole(of element: AXUIElement) -> String? {
        AXClient.string(of: element, attribute: kAXSubroleAttribute as String)
    }

    func actionNames(of element: AXUIElement) -> [String] {
        AXClient.actionNames(of: element)
    }

    func perform(_ action: String, on element: AXUIElement) -> Bool {
        AXClient.perform(action, on: element) == .success
    }
}
