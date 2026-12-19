import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "notifications")

/// Serializes notification dismiss-all runs so overlapping calls never race
/// against Notification Center animations or double-toggle the clock item.
actor NotificationDismissalGate {
    static let shared = NotificationDismissalGate()
    private var tail: Task<Void, Never>?

    func run<T: Sendable>(_ operation: @Sendable @escaping () async -> T) async -> T {
        let previous = tail
        let current = Task.detached(priority: .userInitiated) {
            await previous?.value
            return await operation()
        }
        tail = Task.detached(priority: .userInitiated) { _ = await current.value }
        return await current.value
    }
}

/// The live edge of notification dismissal: reads Notification Center's
/// accessibility tree and hands it to `NotificationDismissal`.
enum NotificationDismisser {
    static let bundleID = "com.apple.notificationcenterui"

    /// Read once off the main thread: the loctable is large and fixed for the
    /// life of the process.
    private static let dismissNames = DismissNames.localized()

    /// Notification Center is a busy system agent; bound how long a single AX
    /// call may block.
    static let messagingTimeout: Float = 1

    /// Dismisses every notification currently on screen — banners, and stacks
    /// in the open Notification Center. Does nothing without Accessibility
    /// permission or when there are no notifications.
    @MainActor
    static func dismissAll() {
        guard let pid = notificationCenterPID() else { return }
        let names = dismissNames
        let timeout = messagingTimeout
        Task.detached(priority: .userInitiated) {
            await NotificationDismissalGate.shared.run {
                let tree = LiveNotificationTree(timeout: timeout)
                let dismissed = await NotificationDismissal.drainAll(
                    in: tree,
                    roots: { liveWindows(pid: pid, timeout: timeout) },
                    names: names
                )
                let remaining = NotificationDismissal.targets(
                    in: tree, roots: liveWindows(pid: pid, timeout: timeout), names: names
                )
                if remaining.isEmpty {
                    log.info("dismissed \(dismissed) notification(s)")
                } else {
                    let summary = summarizeTargets(remaining, in: tree)
                    log.warning("dismissed \(dismissed) notification(s), \(remaining.count) left: \(summary)")
                }
            }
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
        let tree = LiveNotificationTree(timeout: messagingTimeout)
        let windows = liveWindows(pid: pid)
        return NotificationDismissal.targets(in: tree, roots: windows, names: dismissNames).map {
            "\(tree.subrole(of: $0.element) ?? "?") → \(NotificationDismissal.displayName(of: $0.action) ?? "?")"
        }
    }
    #endif

    static func notificationCenterPID() -> pid_t? {
        guard AXIsProcessTrusted() else {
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

    static func liveWindows(pid: pid_t, timeout: Float = messagingTimeout) -> [AXUIElement] {
        let axApp = AXClient.application(pid: pid, timeout: timeout)
        // Windows only: the app element's children also include its menu bar,
        // whose Apple menu is hundreds of items with nothing to dismiss.
        return AXClient.children(
            of: axApp, attribute: kAXWindowsAttribute as String, timeout: timeout
        )
    }

    private static func summarizeTargets(
        _ targets: [NotificationDismissal.Target<AXUIElement>],
        in tree: LiveNotificationTree
    ) -> String {
        targets.map {
            let subrole = tree.subrole(of: $0.element) ?? "?"
            let action = NotificationDismissal.displayName(of: $0.action) ?? "?"
            return "\(subrole)→\(action)"
        }.joined(separator: ", ")
    }
}

/// The live accessibility tree. Not isolated: the AX calls are plain C, and
/// keeping the conformance free of an actor lets tests and callers use it anywhere.
struct LiveNotificationTree: NotificationTree, Sendable {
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
