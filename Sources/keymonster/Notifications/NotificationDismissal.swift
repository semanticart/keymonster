import Foundation

/// The slice of an accessibility tree that notification dismissal reads, so the
/// walk can be tested against hand-built trees without a live Notification
/// Center (which a CI machine can't read anyway).
protocol NotificationTree {
    associatedtype Element

    func children(of element: Element) -> [Element]
    func subrole(of element: Element) -> String?
    /// Raw action names. Notification Center's own actions arrive as
    /// `Name:Close|Target:0x0|Selector:(null)`, not as bare `AXPress`-style names.
    func actionNames(of element: Element) -> [String]
    @discardableResult
    func perform(_ action: String, on element: Element) -> Bool
}

/// The display names Notification Center gives its dismiss verbs. English is
/// always included; `localized(from:)` adds every translation Notification
/// Center ships, so the match works whatever language it is running in.
struct DismissNames: Sendable {
    private let lowercased: Set<String>

    init(_ names: some Sequence<String>) {
        lowercased = Set(names.map(Self.normalize))
    }

    static let dismissKeys = [
        "Close", "Clear All", "Clear", "Dismiss", "Dismiss All", "Clear All Notifications"
    ]
    static let english = DismissNames(dismissKeys)

    func contains(_ name: String) -> Bool { lowercased.contains(Self.normalize(name)) }

    private static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Where Notification Center keeps its strings: one table per language.
    static let loctableURL = URL(fileURLWithPath:
        "/System/Library/CoreServices/NotificationCenter.app/Contents/Resources/Localizable.loctable")

    /// Collects `keys` plus every translated value for each key across all
    /// `[language: [key: string]]` tables in a `Localizable.loctable`.
    static func localizedNames(for keys: [String], fromTables tables: [String: Any]) -> DismissNames {
        var names = keys
        for case let table as [String: Any] in tables.values {
            for key in keys {
                if let translated = table[key] as? String { names.append(translated) }
            }
        }
        return DismissNames(names)
    }

    /// Reads the loctable at `url` and collects translations for `keys`; falls
    /// back to English `keys` when missing or unreadable.
    static func localizedNames(for keys: [String], from url: URL = loctableURL) -> DismissNames {
        guard let data = try? Data(contentsOf: url),
              let tables = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any] else { return DismissNames(keys) }
        return localizedNames(for: keys, fromTables: tables)
    }

    /// The dismiss verbs from a `Localizable.loctable`, in every language plus English.
    static func localized(fromTables tables: [String: Any]) -> DismissNames {
        localizedNames(for: dismissKeys, fromTables: tables)
    }

    /// Reads the loctable at `url` for dismiss verbs; English alone when missing or unreadable.
    static func localized(from url: URL = loctableURL) -> DismissNames {
        localizedNames(for: dismissKeys, from: url)
    }
}

/// Finds notification banners and stacks in Notification Center's tree and
/// presses their dismiss action. Pure over `NotificationTree`.
///
/// Notification Center models each banner as an `AXGroup` with subrole
/// `AXNotificationCenterBanner` carrying custom actions such as `Show` and
/// `Close`. A stack of grouped notifications offers `Clear All` instead, which
/// removes the whole stack, so it wins over `Close` when both are present.
enum NotificationDismissal {
    /// Every notification element carries this subrole prefix
    /// (`AXNotificationCenterBanner`, `AXNotificationCenterAlert`, …); matching
    /// the prefix keeps stacks and alert-style notifications working even though
    /// only the banner is confirmed against a live system.
    static let subrolePrefix = "AXNotificationCenter"

    /// The display name inside a custom action string (`Name:Close\nTarget:…`),
    /// or nil when it isn't one of Notification Center's custom actions.
    static func displayName(of action: String) -> String? {
        guard action.hasPrefix("Name:") else { return nil }
        let rest = action.dropFirst("Name:".count)
        return String(rest.prefix { $0 != "\n" && $0 != "|" })
    }

    /// The action to press to dismiss a notification offering `actions`, or nil.
    ///
    /// Notification Center always puts its own dismiss verb (`Close` on a
    /// banner, `Clear All` on a stack) *last*, after `Show` and any actions the
    /// posting app adds, so position finds it in every language. The name must
    /// still be a known dismiss verb: that guards against a future layout change
    /// pressing something else, and it is why an app's own action that happens to
    /// be called "Close" earlier in the list is never mistaken for the real one.
    static func dismissAction(in actions: [String], names: DismissNames) -> String? {
        guard let last = actions.last(where: { $0.hasPrefix("Name:") }),
              let name = displayName(of: last), names.contains(name) else { return nil }
        return last
    }

    /// A notification element and the dismiss action to press on it.
    struct Target<Element> {
        let element: Element
        let action: String
    }

    /// Every dismissable notification under `roots`, in document order. A
    /// notification that is dismissable is never descended into: a stack's
    /// `Clear All` already covers the banners inside it.
    static func targets<Tree: NotificationTree>(
        in tree: Tree, roots: [Tree.Element], names: DismissNames, maxNodes: Int = 5000
    ) -> [Target<Tree.Element>] {
        var found: [Target<Tree.Element>] = []
        var pending = roots.reversed().map { $0 }
        var visited = 0
        while let element = pending.popLast(), visited < maxNodes {
            visited += 1
            if tree.subrole(of: element)?.hasPrefix(subrolePrefix) == true,
               let action = dismissAction(in: tree.actionNames(of: element), names: names) {
                found.append(Target(element: element, action: action))
                continue
            }
            pending.append(contentsOf: tree.children(of: element).reversed())
        }
        return found
    }

    /// Tuning parameters for multi-pass notification draining.
    struct DrainOptions: Sendable {
        var maxPasses: Int = 20
        var maxStalledPasses: Int = 4
        var maxZeroActionPasses: Int = 2
        var pollInterval: Duration = .milliseconds(50)
        var settlePolls: Int = 4
    }

    /// Tuning parameters for draining banners and, when needed, opening
    /// Notification Center via the menu-bar clock.
    struct CenterDrainOptions: Sendable {
        var drain: DrainOptions = .init()
        var closeWaitInterval: Duration = .milliseconds(50)
        var closeWaitPolls: Int = 4
        var openPollInterval: Duration = .milliseconds(50)
        var openPollAttempts: Int = 24
        var postOpenSettle: Duration = .milliseconds(100)
    }

    /// Outcome of draining live banners and optionally Notification Center.
    struct CenterDrainResult: Equatable, Sendable {
        let dismissed: Int
        let remaining: Int
        let openedNotificationCenter: Bool
    }

    /// Dismisses every notification found under `roots` and returns how many
    /// actions succeeded. Targets are all collected before any is pressed, since
    /// dismissing one animates the tree and would invalidate a live walk.
    @discardableResult
    static func dismissAll<Tree: NotificationTree>(
        in tree: Tree, roots: [Tree.Element], names: DismissNames
    ) -> Int {
        targets(in: tree, roots: roots, names: names)
            .filter { tree.perform($0.action, on: $0.element) }
            .count
    }

    private struct DrainContext<Tree: NotificationTree> {
        let tree: Tree
        let roots: () -> [Tree.Element]
        let names: DismissNames
        let sleep: (Duration) async -> Void
    }

    /// Re-scans and dismisses notifications across multiple passes so animated
    /// removals and virtualized Notification Center stacks drain completely.
    @discardableResult
    static func drainAll<Tree: NotificationTree>(
        in tree: Tree,
        roots: @escaping () -> [Tree.Element],
        names: DismissNames,
        options: DrainOptions = .init(),
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> Int {
        let context = DrainContext(tree: tree, roots: roots, names: names, sleep: sleep)
        return await drainAll(context: context, options: options)
    }

    /// Drains live banners and, if none were cleared (or `forceOpenNotificationCenter`
    /// is true), opens Notification Center via `pressClock`, drains its contents,
    /// and closes the empty drawer if we opened it.
    static func drainIncludingNotificationCenter<Tree: NotificationTree>(
        in tree: Tree,
        roots: @escaping () -> [Tree.Element],
        names: DismissNames,
        forceOpenNotificationCenter: Bool = false,
        pressClock: () -> Bool,
        options: CenterDrainOptions = .init(),
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> CenterDrainResult {
        let context = DrainContext(tree: tree, roots: roots, names: names, sleep: sleep)
        var totalDismissed = await drainAll(context: context, options: options.drain)
        if !forceOpenNotificationCenter && totalDismissed > 0 {
            let remaining = targets(in: tree, roots: roots(), names: names).count
            return CenterDrainResult(
                dismissed: totalDismissed, remaining: remaining, openedNotificationCenter: false
            )
        }

        if !roots().isEmpty {
            let extra = await waitForClosingWindows(
                context: context,
                forceOpenNotificationCenter: forceOpenNotificationCenter,
                options: options
            )
            totalDismissed += extra.dismissed
            if extra.shouldStop {
                let remaining = targets(in: tree, roots: roots(), names: names).count
                return CenterDrainResult(
                    dismissed: totalDismissed, remaining: remaining, openedNotificationCenter: false
                )
            }
        }

        return await openAndDrainNotificationCenter(
            context: context,
            priorDismissed: totalDismissed,
            pressClock: pressClock,
            options: options
        )
    }

    private static func drainAll<Tree: NotificationTree>(
        context: DrainContext<Tree>,
        options: DrainOptions
    ) async -> Int {
        var totalDismissed = 0
        var stalledPasses = 0
        var zeroActionPasses = 0
        var current = targets(in: context.tree, roots: context.roots(), names: context.names)

        for _ in 0..<max(1, options.maxPasses) where !current.isEmpty {
            let beforeCount = current.count
            // Dismiss bottom-to-top so removing an earlier item doesn't shift
            // later targets mid-pass.
            let passPerformed = current.reversed()
                .filter { context.tree.perform($0.action, on: $0.element) }
                .count
            totalDismissed += passPerformed

            if passPerformed == 0 {
                zeroActionPasses += 1
                if zeroActionPasses >= max(1, options.maxZeroActionPasses) { break }
            } else {
                zeroActionPasses = 0
            }

            let next = await settleTargets(
                context: context, polls: options.settlePolls, interval: options.pollInterval
            )
            if next.isEmpty { break }

            stalledPasses = next.count < beforeCount ? 0 : stalledPasses + 1
            if stalledPasses >= max(1, options.maxStalledPasses) { break }
            current = next
        }

        return totalDismissed
    }

    private static func settleTargets<Tree: NotificationTree>(
        context: DrainContext<Tree>,
        polls: Int,
        interval: Duration
    ) async -> [Target<Tree.Element>] {
        var latest: [Target<Tree.Element>] = []
        for _ in 0..<max(1, polls) {
            await context.sleep(interval)
            latest = targets(in: context.tree, roots: context.roots(), names: context.names)
            if latest.isEmpty { return [] }
        }
        return latest
    }

    private static func waitForClosingWindows<Tree: NotificationTree>(
        context: DrainContext<Tree>,
        forceOpenNotificationCenter: Bool,
        options: CenterDrainOptions
    ) async -> (dismissed: Int, shouldStop: Bool) {
        var dismissed = 0
        for _ in 0..<max(1, options.closeWaitPolls) {
            await context.sleep(options.closeWaitInterval)
            let currentRoots = context.roots()
            if currentRoots.isEmpty {
                return (dismissed, false)
            }
            if !targets(in: context.tree, roots: currentRoots, names: context.names).isEmpty {
                dismissed += await drainAll(context: context, options: options.drain)
                if !forceOpenNotificationCenter {
                    return (dismissed, true)
                }
            }
        }
        // Windows remained non-empty without closing: Notification Center is
        // already open, so avoid toggling the clock.
        return (dismissed, !context.roots().isEmpty)
    }

    private static func openAndDrainNotificationCenter<Tree: NotificationTree>(
        context: DrainContext<Tree>,
        priorDismissed: Int,
        pressClock: () -> Bool,
        options: CenterDrainOptions
    ) async -> CenterDrainResult {
        let windowsBeforeOpen = context.roots().count
        guard pressClock() else {
            let remaining = targets(in: context.tree, roots: context.roots(), names: context.names).count
            return CenterDrainResult(
                dismissed: priorDismissed, remaining: remaining, openedNotificationCenter: false
            )
        }

        var appeared = false
        for _ in 0..<max(1, options.openPollAttempts) {
            await context.sleep(options.openPollInterval)
            if !targets(in: context.tree, roots: context.roots(), names: context.names).isEmpty {
                appeared = true
                break
            }
        }

        var ncDismissed = 0
        if appeared {
            await context.sleep(options.postOpenSettle)
            ncDismissed = await drainAll(context: context, options: options.drain)
        }

        let remaining = targets(in: context.tree, roots: context.roots(), names: context.names).count
        if remaining == 0 && context.roots().count > windowsBeforeOpen {
            _ = pressClock()
        }
        return CenterDrainResult(
            dismissed: priorDismissed + ncDismissed,
            remaining: remaining,
            openedNotificationCenter: true
        )
    }
}
