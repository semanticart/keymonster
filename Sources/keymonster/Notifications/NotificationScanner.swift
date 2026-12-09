import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "notifications.scanner")

struct NotificationScanResult: Sendable {
    let entries: [NotificationEntry]
    let elements: [Int: AXElementBox]

    static let empty = NotificationScanResult(entries: [], elements: [:])
}

/// Live accessibility reader and action executor for macOS Notification Center.
enum NotificationScanner {
    static let menuBarBundleIDs = [
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.systemuiserver"
    ]

    private static let actionNames = NotificationActionNames.localized()
    private static let messagingTimeout: Float = 1

    /// Scans Notification Center's windows (never its menu bar) synchronously.
    static func scan(isLiveBanner: Bool = true) -> NotificationScanResult {
        guard let pid = notificationCenterPID() else { return .empty }
        let axApp = AXClient.application(pid: pid, timeout: messagingTimeout)
        let windows = AXClient.children(
            of: axApp, attribute: kAXWindowsAttribute as String, timeout: messagingTimeout
        )
        let tree = LiveNotificationReadingTree(timeout: messagingTimeout)
        let items = NotificationReader.read(
            in: tree,
            roots: windows.map(AXElementBox.init),
            actionNames: actionNames,
            isLiveBanner: isLiveBanner
        )
        var elements: [Int: AXElementBox] = [:]
        elements.reserveCapacity(items.count)
        for item in items {
            elements[item.entry.id] = item.element
        }
        return NotificationScanResult(entries: items.map(\.entry), elements: elements)
    }

    /// Scans live banners first; if none are visible, triggers the menu-bar
    /// Clock via AX (`AXPress`) and polls briefly to snapshot Notification Center.
    /// Any collapsed stacks are expanded in place so individual items appear.
    static func scanIncludingNotificationCenter() async -> NotificationScanResult {
        let initial = await Task.detached(priority: .userInitiated) {
            scan(isLiveBanner: true)
        }.value
        if !initial.entries.isEmpty {
            return initial.entries.contains(where: \.isStack)
                ? await expandStacks(in: initial, isLiveBanner: true)
                : initial
        }

        let pressed = await Task.detached(priority: .userInitiated) {
            pressClockMenuBarItem()
        }.value
        guard pressed else { return .empty }

        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(50))
            let result = await Task.detached(priority: .userInitiated) {
                scan(isLiveBanner: false)
            }.value
            if !result.entries.isEmpty {
                return result.entries.contains(where: \.isStack)
                    ? await expandStacks(in: result, isLiveBanner: false)
                    : result
            }
        }
        return .empty
    }

    /// Executes `rawAction` on `entry`. Uses `cachedElement` directly for live
    /// banners; if invalid or from the Notification Center drawer, briefly opens
    /// Notification Center via `AXPress`, re-matches by signature, and executes.
    @discardableResult
    static func performAction(
        _ rawAction: String,
        on entry: NotificationEntry,
        cachedElement: AXElementBox?
    ) async -> Bool {
        if entry.isLiveBanner, let cachedElement {
            let direct = await Task.detached(priority: .userInitiated) {
                AXClient.perform(rawAction, on: cachedElement.element) == .success
            }.value
            if direct { return true }
        }

        if let element = await resolveElement(for: entry) {
            return await Task.detached(priority: .userInitiated) {
                AXClient.perform(rawAction, on: element.element) == .success
            }.value
        }
        return false
    }

    /// Dismisses every visible notification, opening Notification Center first
    /// if no banners are floating.
    @discardableResult
    static func dismissAllIncludingNotificationCenter() async -> Int {
        let immediate = await Task.detached(priority: .userInitiated) {
            dismissCurrentWindows()
        }.value
        if immediate > 0 { return immediate }

        let pressed = await Task.detached(priority: .userInitiated) {
            pressClockMenuBarItem()
        }.value
        guard pressed else { return 0 }

        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(50))
            let count = await Task.detached(priority: .userInitiated) {
                dismissCurrentWindows()
            }.value
            if count > 0 { return count }
        }
        return 0
    }

    @discardableResult
    static func pressClockMenuBarItem() -> Bool {
        guard let clock = findClockMenuBarItem() else {
            log.info("press clock: menu bar clock item not found")
            return false
        }
        return AXClient.perform(kAXPressAction as String, on: clock) == .success
    }

    #if DEBUG
    static func describeTargets() -> [String] {
        var lines: [String] = []
        let result = scan(isLiveBanner: true)
        if result.entries.isEmpty {
            lines.append("(0 live notifications)")
        } else {
            for entry in result.entries {
                let actionSummary = entry.actions.map(\.title).joined(separator: ", ")
                let line = "[\(entry.id)] \(entry.subrole) "
                    + "\"\(entry.appName)\" | \"\(entry.title)\" actions:[\(actionSummary)]"
                lines.append(line)
            }
        }
        lines.append("menu bar clock: \(findClockMenuBarItem() != nil ? "found" : "NOT FOUND")")
        return lines
    }

    @MainActor
    static func verifyPalette(outputPath: String) async {
        let result = await scanIncludingNotificationCenter()
        var lines = ["scanned: \(result.entries.count) entry(s)"]
        for entry in result.entries {
            let acts = entry.actions.map(\.title).joined(separator: ", ")
            lines.append(
                "  [\(entry.id)] live=\(entry.isLiveBanner) stack=\(entry.isStack) "
                + "app=\"\(entry.appName)\" title=\"\(entry.title)\" body=\"\(entry.body)\" actions=[\(acts)]"
            )
        }

        if let testEntry = result.entries.first(where: {
            $0.rawLabel.localizedCaseInsensitiveContains("Keymonster Palette Verify")
        }), let dismissAction = testEntry.dismissAction {
            try? await Task.sleep(for: .milliseconds(450))
            let dismissed = await performAction(
                dismissAction, on: testEntry, cachedElement: result.elements[testEntry.id]
            )
            lines.append("dismissTestEntry: \(dismissed)")
        }

        try? lines.joined(separator: "\n").appending("\n")
            .write(toFile: outputPath, atomically: true, encoding: .utf8)
    }
    #endif

    // MARK: - Private

    private static func expandStacks(
        in result: NotificationScanResult,
        isLiveBanner: Bool
    ) async -> NotificationScanResult {
        let boxes = result.entries.filter(\.isStack).prefix(5).compactMap { result.elements[$0.id] }
        return await pressStacksAndPoll(boxes, isLiveBanner: isLiveBanner) { expanded in
            if !expanded.entries.isEmpty,
               expanded.entries.count > result.entries.count || !expanded.entries.contains(where: \.isStack) {
                return expanded
            }
            return nil
        } ?? result
    }

    private static func resolveElement(for entry: NotificationEntry) async -> AXElementBox? {
        let existing = await Task.detached(priority: .userInitiated) { scan(isLiveBanner: false) }.value
        if let hit = matchElement(in: existing, for: entry) { return hit }
        if !existing.entries.isEmpty {
            return await expandMatchingStacks(in: existing, for: entry)
        }
        guard await Task.detached(priority: .userInitiated, operation: { pressClockMenuBarItem() }).value else {
            return nil
        }
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(50))
            let result = await Task.detached(priority: .userInitiated) { scan(isLiveBanner: false) }.value
            if let hit = matchElement(in: result, for: entry) { return hit }
            if !result.entries.isEmpty {
                return await expandMatchingStacks(in: result, for: entry)
            }
        }
        return nil
    }

    private static func expandMatchingStacks(
        in result: NotificationScanResult,
        for entry: NotificationEntry
    ) async -> AXElementBox? {
        let matching = result.entries.filter {
            $0.isStack && (entry.appName == "Notification" || $0.appName == entry.appName)
        }
        let boxes = (matching.isEmpty ? result.entries.filter(\.isStack) : matching)
            .prefix(5).compactMap { result.elements[$0.id] }
        return await pressStacksAndPoll(boxes, isLiveBanner: false) { expanded in
            matchElement(in: expanded, for: entry)
        }
    }

    private static func pressStacksAndPoll<T: Sendable>(
        _ stackBoxes: [AXElementBox],
        isLiveBanner: Bool,
        match: @Sendable (NotificationScanResult) -> T?
    ) async -> T? {
        guard !stackBoxes.isEmpty else { return nil }
        let pressedAny = await Task.detached(priority: .userInitiated) {
            var didPress = false
            for box in stackBoxes where AXClient.perform(kAXPressAction as String, on: box.element) == .success {
                didPress = true
            }
            return didPress
        }.value
        guard pressedAny else { return nil }

        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(50))
            let expanded = await Task.detached(priority: .userInitiated) { scan(isLiveBanner: isLiveBanner) }.value
            if let found = match(expanded) { return found }
        }
        return nil
    }

    private static func matchElement(
        in result: NotificationScanResult,
        for entry: NotificationEntry
    ) -> AXElementBox? {
        let hit = result.entries.first { $0.signature == entry.signature }
            ?? result.entries.first { $0.rawLabel == entry.rawLabel }
            ?? result.entries.first { $0.appName == entry.appName && $0.title == entry.title }
        return hit.flatMap { result.elements[$0.id] }
    }

    private static func dismissCurrentWindows() -> Int {
        guard let pid = notificationCenterPID() else { return 0 }
        let windows = AXClient.children(
            of: AXClient.application(pid: pid, timeout: messagingTimeout),
            attribute: kAXWindowsAttribute as String,
            timeout: messagingTimeout
        )
        return NotificationDismissal.dismissAll(
            in: LiveDismissalTree(timeout: messagingTimeout), roots: windows, names: actionNames.dismiss
        )
    }

    private static func notificationCenterPID() -> pid_t? {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.runningApplications.first(where: {
                  $0.bundleIdentifier == NotificationDismisser.bundleID
              }) else { return nil }
        return app.processIdentifier
    }

    private static func findClockMenuBarItem() -> AXUIElement? {
        NotificationClockFinder.find(bundleIDs: menuBarBundleIDs, timeout: messagingTimeout)
    }
}

private enum NotificationClockFinder {
    static func find(bundleIDs: [String], timeout: Float) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let barAttributes = [kAXExtrasMenuBarAttribute as String, kAXMenuBarAttribute as String]
        for bundleID in bundleIDs {
            guard let app = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleIdentifier == bundleID
            }) else { continue }
            let axApp = AXClient.application(pid: app.processIdentifier, timeout: timeout)
            for attribute in barAttributes {
                guard let menuBar = AXClient.element(of: axApp, attribute: attribute, timeout: timeout) else {
                    continue
                }
                if let match = clockItem(in: menuBar, timeout: timeout) { return match }
            }
        }
        return nil
    }

    private static func clockItem(in menuBar: AXUIElement, timeout: Float) -> AXUIElement? {
        var pending = AXClient.children(of: menuBar, timeout: timeout).reversed().map { $0 }
        var visited = 0
        while let element = pending.popLast(), visited < 80 {
            visited += 1
            if isClockItem(element) { return element }
            pending.append(contentsOf: AXClient.children(of: element, timeout: timeout).reversed())
        }
        return nil
    }

    private static func isClockItem(_ element: AXUIElement) -> Bool {
        let values = AXClient.attributes(of: element, [
            kAXIdentifierAttribute as String, kAXTitleAttribute as String,
            kAXDescriptionAttribute as String, kAXSubroleAttribute as String
        ])
        let identifier = (values[0] as? String) ?? ""
        let title = (values[1] as? String) ?? ""
        let description = (values[2] as? String) ?? ""
        let subrole = (values[3] as? String) ?? ""
        if identifier == "com.apple.menuextra.clock"
            || identifier.localizedCaseInsensitiveContains("clock")
            || description.localizedCaseInsensitiveContains("clock")
            || title.localizedCaseInsensitiveContains("clock") {
            return true
        }
        return subrole == "AXMenuExtra" && (title.contains(":") || description.contains(":"))
    }
}

private struct LiveNotificationReadingTree: NotificationReadingTree {
    let timeout: Float

    func children(of element: AXElementBox) -> [AXElementBox] {
        AXClient.children(of: element.element, timeout: timeout).map(AXElementBox.init)
    }

    func subrole(of element: AXElementBox) -> String? {
        AXClient.string(of: element.element, attribute: kAXSubroleAttribute as String)
    }

    func label(of element: AXElementBox) -> String? {
        let values = AXClient.attributes(of: element.element, [
            kAXTitleAttribute as String,
            kAXDescriptionAttribute as String,
            kAXValueAttribute as String
        ])
        for candidate in values {
            if let text = candidate as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    func actionNames(of element: AXElementBox) -> [String] {
        AXClient.actionNames(of: element.element)
    }

    func perform(_ action: String, on element: AXElementBox) -> Bool {
        AXClient.perform(action, on: element.element) == .success
    }
}

private struct LiveDismissalTree: NotificationTree {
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
