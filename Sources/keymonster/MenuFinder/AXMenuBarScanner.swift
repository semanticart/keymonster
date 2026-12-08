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
enum AXMenuBarScanner {
    struct Scan {
        let items: [MenuBarItem]
        /// The pressable element for each item, keyed by `MenuBarItem.id`.
        let elements: [Int: AXUIElement]
        let appName: String
    }

    private struct AsyncResult: Sendable {
        let items: [MenuBarItem]
        let elements: [Int: AXElementBox]
        let appName: String
    }

    /// Bounds so a pathological menu can't hang the app: recursion depth, total
    /// item count, and wall-clock. Items beyond a cap simply don't appear.
    private static let maxDepth = 8
    private static let maxItems = 2000
    private static let timeBudget: TimeInterval = 1.0

    @MainActor
    static func scan(app: NSRunningApplication) -> Scan? {
        guard let axApp = AXClient.application(app) else {
            log.info("skipping menu bar scan for own process")
            return nil
        }
        let bundleID = app.bundleIdentifier ?? "?"
        let localizedName = app.localizedName
        guard let result = performScan(
            axApp: axApp, bundleID: bundleID, localizedName: localizedName
        ) else {
            return nil
        }
        return Scan(
            items: result.items,
            elements: result.elements.mapValues(\.element),
            appName: result.appName
        )
    }

    @MainActor
    static func scanAsync(app: NSRunningApplication) async -> Scan? {
        guard let axApp = AXClient.application(app) else {
            log.info("skipping menu bar scan for own process")
            return nil
        }
        let box = AXElementBox(element: axApp)
        let bundleID = app.bundleIdentifier ?? "?"
        let localizedName = app.localizedName
        let result = await Task.detached(priority: .userInitiated) {
            performScan(
                axApp: box.element,
                bundleID: bundleID,
                localizedName: localizedName,
                shouldStop: { Task.isCancelled }
            )
        }.value
        guard !Task.isCancelled, let result else { return nil }
        return Scan(
            items: result.items,
            elements: result.elements.mapValues(\.element),
            appName: result.appName
        )
    }

    private static func performScan(
        axApp: AXUIElement,
        bundleID: String,
        localizedName: String?,
        shouldStop: @escaping () -> Bool = { false }
    ) -> AsyncResult? {
        guard let menuBar = AXClient.element(of: axApp, attribute: kAXMenuBarAttribute as String) else {
            log.info("no menu bar for \(bundleID)")
            return nil
        }

        var collector = Collector(deadline: Date().addingTimeInterval(timeBudget), shouldStop: shouldStop)
        // Skip the first top-level menu: it's the system Apple menu, whose items
        // (About This Mac, Sleep, …) belong to macOS, not the active app.
        for topMenu in AXClient.children(of: menuBar).dropFirst() {
            guard collector.canContinue else { break }
            let values = AXClient.attributes(of: topMenu, [
                kAXTitleAttribute as String,
                kAXChildrenAttribute as String
            ])
            guard let menu = submenu(inChildren: AXClient.elements(from: values[1])) else { continue }
            let title = values[0] as? String ?? ""
            collector.walk(menu: menu, path: title.isEmpty ? [] : [title], depth: 1)
        }

        guard !shouldStop() else { return nil }
        log.debug("scanned \(collector.items.count) menu item(s) for \(bundleID)")
        let appName = localizedName
            ?? AXClient.string(of: menuBar, attribute: kAXTitleAttribute as String)
            ?? ""
        return AsyncResult(
            items: collector.items,
            elements: collector.elements,
            appName: appName
        )
    }

    /// Trigger a menu item by synthesizing its press action.
    @discardableResult
    static func press(_ element: AXUIElement) -> AXError {
        let result = AXClient.perform(kAXPressAction as String, on: element)
        if result != .success {
            log.error("menu item press failed with AXError \(result.rawValue)")
        }
        return result
    }

    // MARK: - Traversal

    /// Accumulates leaves depth-first while enforcing the scan bounds.
    private struct Collector {
        let deadline: Date
        let shouldStop: () -> Bool
        var items: [MenuBarItem] = []
        var elements: [Int: AXElementBox] = [:]
        private var nextID = 0
        private var visited: Set<AXElementRef> = []

        init(deadline: Date, shouldStop: @escaping () -> Bool) {
            self.deadline = deadline
            self.shouldStop = shouldStop
        }

        var canContinue: Bool {
            items.count < maxItems && Date() < deadline && !shouldStop()
        }

        mutating func walk(menu: AXUIElement, path: [String], depth: Int) {
            guard depth <= maxDepth, canContinue else { return }
            guard visited.insert(AXElementRef(element: menu)).inserted else { return }

            for item in AXClient.children(of: menu) {
                guard canContinue else { return }
                let values = AXClient.attributes(of: item, [
                    kAXEnabledAttribute as String,
                    kAXTitleAttribute as String,
                    kAXChildrenAttribute as String
                ])
                let enabled = (values[0] as? NSNumber)?.boolValue ?? true
                guard enabled else { continue }
                let title = (values[1] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                if let sub = submenu(inChildren: AXClient.elements(from: values[2])) {
                    // A container: descend, extending the breadcrumb by its label.
                    walk(menu: sub, path: title.isEmpty ? path : path + [title], depth: depth + 1)
                } else if !title.isEmpty {
                    // An actionable leaf. Disabled items and separators (no title)
                    // are skipped — there's nothing to run.
                    items.append(MenuBarItem(id: nextID, path: path, title: title))
                    elements[nextID] = AXElementBox(element: item)
                    nextID += 1
                }
            }
        }
    }

    private static func submenu(inChildren children: [AXUIElement]) -> AXUIElement? {
        children.first {
            AXClient.string(of: $0, attribute: kAXRoleAttribute as String) == kAXMenuRole
        }
    }
}
