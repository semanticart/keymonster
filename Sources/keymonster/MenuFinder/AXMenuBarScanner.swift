import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "menufinder.scanner")

/// Reads an app's menu bar through the accessibility API and returns every
/// enabled, actionable leaf item, plus the `AXUIElement` to press for each. The
/// structure is the one AppKit builds for a standard `NSMenu`: the menu bar's
/// children are the top-level menus, each holds an `AXMenu`, and that menu's
/// children are `AXMenuItem`s — items with their own submenu recurse, leaves are
/// collected. Reading attributes never opens a menu on screen (only pressing
/// does), so scanning is invisible.
@MainActor
enum AXMenuBarScanner {
    struct Scan {
        let items: [MenuBarItem]
        /// The pressable element for each item, keyed by `MenuBarItem.id`.
        let elements: [Int: AXUIElement]
        let appName: String
    }

    /// Bounds so a pathological menu can't hang the app: recursion depth, total
    /// item count, and wall-clock. Items beyond a cap simply don't appear.
    private static let maxDepth = 8
    private static let maxItems = 2000
    private static let timeBudget: TimeInterval = 1.0

    static func scan(app: NSRunningApplication) -> Scan? {
        guard let axApp = AXClient.application(app) else {
            log.info("skipping menu bar scan for own process")
            return nil
        }
        guard let menuBar = AXClient.element(of: axApp, attribute: kAXMenuBarAttribute as String) else {
            log.info("no menu bar for \(app.bundleIdentifier ?? "?")")
            return nil
        }

        var collector = Collector(deadline: Date().addingTimeInterval(timeBudget))
        // Skip the first top-level menu: it's the system Apple menu, whose items
        // (About This Mac, Sleep, …) belong to macOS, not the active app.
        for topMenu in AXClient.children(of: menuBar).dropFirst() {
            guard collector.items.count < maxItems, Date() < collector.deadline else { break }
            guard let menu = submenu(of: topMenu) else { continue }
            let title = AXClient.string(of: topMenu, attribute: kAXTitleAttribute as String) ?? ""
            collector.walk(menu: menu, path: title.isEmpty ? [] : [title], depth: 1)
        }

        log.debug("scanned \(collector.items.count) menu item(s) for \(app.bundleIdentifier ?? "?")")
        return Scan(
            items: collector.items,
            elements: collector.elements,
            appName: app.localizedName ?? AXClient.string(of: menuBar, attribute: kAXTitleAttribute as String) ?? ""
        )
    }

    /// Trigger a menu item by synthesizing its press action.
    static func press(_ element: AXUIElement) {
        let result = AXClient.perform(kAXPressAction as String, on: element)
        if result != .success {
            log.error("menu item press failed with AXError \(result.rawValue)")
        }
    }

    // MARK: - Traversal

    /// Accumulates leaves depth-first while enforcing the scan bounds.
    @MainActor
    private struct Collector {
        let deadline: Date
        var items: [MenuBarItem] = []
        var elements: [Int: AXUIElement] = [:]
        private var nextID = 0

        init(deadline: Date) { self.deadline = deadline }

        mutating func walk(menu: AXUIElement, path: [String], depth: Int) {
            guard depth <= maxDepth, items.count < maxItems, Date() < deadline else { return }

            for item in AXClient.children(of: menu) {
                guard items.count < maxItems, Date() < deadline else { return }
                guard isEnabled(item) else { continue }
                let title = (AXClient.string(of: item, attribute: kAXTitleAttribute as String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                if let sub = submenu(of: item) {
                    // A container: descend, extending the breadcrumb by its label.
                    walk(menu: sub, path: title.isEmpty ? path : path + [title], depth: depth + 1)
                } else if !title.isEmpty {
                    // An actionable leaf. Disabled items and separators (no title)
                    // are skipped — there's nothing to run.
                    items.append(MenuBarItem(id: nextID, path: path, title: title))
                    elements[nextID] = item
                    nextID += 1
                }
            }
        }
    }

    private static func submenu(of element: AXUIElement) -> AXUIElement? {
        AXClient.children(of: element).first {
            AXClient.string(of: $0, attribute: kAXRoleAttribute as String) == kAXMenuRole
        }
    }

    /// Whether a menu item is actionable. Only an explicit `false` disables it;
    /// a missing or unreadable attribute is treated as enabled, so a quirk in one
    /// app can't silently blank the whole list.
    private static func isEnabled(_ element: AXUIElement) -> Bool {
        AXClient.bool(of: element, attribute: kAXEnabledAttribute as String) ?? true
    }
}
