import AppKit
import Foundation

/// The slice of an accessibility tree needed to read and act on notifications
/// without a live Notification Center.
protocol NotificationReadingTree {
    associatedtype Element

    func children(of element: Element) -> [Element]
    func subrole(of element: Element) -> String?
    func label(of element: Element) -> String?
    func actionNames(of element: Element) -> [String]
    @discardableResult
    func perform(_ action: String, on element: Element) -> Bool
}

/// One keyboard- or button-triggerable action for a notification entry.
struct NotificationAction: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable {
        case open
        case custom
        case dismiss
    }

    let id: Int
    let title: String
    let rawAction: String
    let kind: Kind
}

/// Stable text/subrole fingerprint used to re-acquire an `AXUIElement` when
/// Notification Center has to be re-opened to execute an action.
struct NotificationSignature: Equatable, Sendable {
    let subrole: String
    let rawLabel: String
}

/// Pure notification model displayed in the Notification Finder Palette.
struct NotificationEntry: Identifiable, Equatable, Sendable {
    let id: Int
    let subrole: String
    let appName: String
    let title: String
    let body: String
    let rawLabel: String
    let isStack: Bool
    let isLiveBanner: Bool
    let primaryAction: String
    let dismissAction: String?
    let actions: [NotificationAction]

    var signature: NotificationSignature {
        NotificationSignature(subrole: subrole, rawLabel: rawLabel)
    }

    var customActions: [NotificationAction] {
        actions.filter { $0.kind == .custom }
    }

    var searchString: String {
        [appName, title, body].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Localized Notification Center verb sets used to classify primary open,
/// dismiss, and internal disclosure actions without exposing "Show Details".
struct NotificationActionNames: Sendable {
    static let showKeys = ["Show"]
    static let ignoredCustomKeys = ["Show Details", "Hide Details"]

    let dismiss: DismissNames
    let show: DismissNames
    let ignoredCustom: DismissNames

    static let english = NotificationActionNames(
        dismiss: .english,
        show: DismissNames(showKeys),
        ignoredCustom: DismissNames(ignoredCustomKeys)
    )

    static func localized(fromTables tables: [String: Any]) -> NotificationActionNames {
        NotificationActionNames(
            dismiss: DismissNames.localized(fromTables: tables),
            show: DismissNames.localizedNames(for: showKeys, fromTables: tables),
            ignoredCustom: DismissNames.localizedNames(for: ignoredCustomKeys, fromTables: tables)
        )
    }

    static func localized(from url: URL = DismissNames.loctableURL) -> NotificationActionNames {
        guard let data = try? Data(contentsOf: url),
              let tables = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any] else { return .english }
        return localized(fromTables: tables)
    }
}

/// Pure discovery and label/action parsing over `NotificationReadingTree`.
enum NotificationReader {
    struct ReadItem<Element> {
        let entry: NotificationEntry
        let element: Element
    }

    /// Reads actionable notifications under `roots` in document order. Does not
    /// descend into an already-matched banner or collapsed stack.
    static func read<Tree: NotificationReadingTree>(
        in tree: Tree,
        roots: [Tree.Element],
        actionNames: NotificationActionNames = .english,
        isLiveBanner: Bool,
        maxNodes: Int = 5000
    ) -> [ReadItem<Tree.Element>] {
        var found: [ReadItem<Tree.Element>] = []
        var pending: [Tree.Element] = roots.reversed()
        var visited = 0
        while let element = pending.popLast(), visited < maxNodes {
            visited += 1
            if let entry = makeEntry(
                id: found.count, from: element, in: tree, actionNames: actionNames, isLiveBanner: isLiveBanner
            ) {
                found.append(ReadItem(entry: entry, element: element))
                continue
            }
            pending.append(contentsOf: tree.children(of: element).reversed())
        }
        return found
    }

    private static func makeEntry<Tree: NotificationReadingTree>(
        id: Int,
        from element: Tree.Element,
        in tree: Tree,
        actionNames: NotificationActionNames,
        isLiveBanner: Bool
    ) -> NotificationEntry? {
        guard let subrole = tree.subrole(of: element),
              subrole.hasPrefix(NotificationDismissal.subrolePrefix) else {
            return nil
        }
        let rawActions = tree.actionNames(of: element)
        let dismissAction = NotificationDismissal.dismissAction(in: rawActions, names: actionNames.dismiss)
        guard let primaryAction = pickPrimaryAction(
            from: rawActions, excluding: dismissAction, actionNames: actionNames
        ) else {
            return nil
        }

        let isStack = subrole.localizedCaseInsensitiveContains("Stack")
        let parsed = extractLabels(for: element, in: tree, stripStackedSuffix: isStack)
        let actions = buildActions(
            from: rawActions,
            isStack: isStack,
            primaryAction: primaryAction,
            dismissAction: dismissAction,
            actionNames: actionNames
        )
        return NotificationEntry(
            id: id,
            subrole: subrole,
            appName: parsed.appName,
            title: parsed.title,
            body: parsed.body,
            rawLabel: parsed.rawLabel,
            isStack: isStack,
            isLiveBanner: isLiveBanner,
            primaryAction: primaryAction,
            dismissAction: dismissAction,
            actions: actions
        )
    }

    private static func pickPrimaryAction(
        from actions: [String],
        excluding dismissAction: String?,
        actionNames: NotificationActionNames
    ) -> String? {
        if let showAction = actions.first(where: {
            $0 != dismissAction
                && NotificationDismissal.displayName(of: $0).map(actionNames.show.contains) == true
        }) {
            return showAction
        }
        if actions.contains("AXPress") {
            return "AXPress"
        }
        return actions.first(where: {
            guard $0 != dismissAction,
                  let name = NotificationDismissal.displayName(of: $0) else { return false }
            return !actionNames.ignoredCustom.contains(name)
        })
    }

    private static func buildActions(
        from rawActions: [String],
        isStack: Bool,
        primaryAction: String,
        dismissAction: String?,
        actionNames: NotificationActionNames
    ) -> [NotificationAction] {
        var result: [NotificationAction] = [
            NotificationAction(
                id: 0,
                title: isStack ? "Expand / Open" : "Open",
                rawAction: primaryAction,
                kind: .open
            )
        ]

        for action in rawActions {
            guard action != dismissAction,
                  action != primaryAction,
                  let name = NotificationDismissal.displayName(of: action),
                  !actionNames.show.contains(name),
                  !actionNames.ignoredCustom.contains(name) else {
                continue
            }
            result.append(NotificationAction(
                id: result.count,
                title: name,
                rawAction: action,
                kind: .custom
            ))
        }

        if let dismissAction {
            let dismissTitle = NotificationDismissal.displayName(of: dismissAction) ?? "Dismiss"
            result.append(NotificationAction(
                id: result.count,
                title: dismissTitle,
                rawAction: dismissAction,
                kind: .dismiss
            ))
        }
        return result
    }

    private struct ParsedLabel {
        let appName: String
        let title: String
        let body: String
        let rawLabel: String
    }

    private static func extractLabels<Tree: NotificationReadingTree>(
        for root: Tree.Element,
        in tree: Tree,
        stripStackedSuffix: Bool
    ) -> ParsedLabel {
        if let direct = trimmedNonEmpty(tree.label(of: root)) {
            let parts = cleanParts(splitCommaParts(direct), stripStackedSuffix: stripStackedSuffix)
            return formatParts(parts, rawLabel: direct)
        }

        var childParts: [String] = []
        var pending = tree.children(of: root).reversed().map { $0 }
        var visited = 0
        while let node = pending.popLast(), visited < 80, childParts.count < 3 {
            visited += 1
            if let text = trimmedNonEmpty(tree.label(of: node)), !childParts.contains(text) {
                childParts.append(text)
            }
            pending.append(contentsOf: tree.children(of: node).reversed())
        }

        let rawLabel = childParts.joined(separator: ", ")
        let rawParts = childParts.count == 1 ? splitCommaParts(childParts[0]) : childParts
        let parts = cleanParts(rawParts, stripStackedSuffix: stripStackedSuffix)
        return formatParts(parts, rawLabel: rawLabel)
    }

    private static func cleanParts(_ parts: [String], stripStackedSuffix: Bool) -> [String] {
        guard stripStackedSuffix,
              parts.count > 1,
              parts.last?.caseInsensitiveCompare("stacked") == .orderedSame else {
            return parts
        }
        return Array(parts.dropLast())
    }

    private static func splitCommaParts(_ text: String) -> [String] {
        text.components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func formatParts(_ parts: [String], rawLabel: String) -> ParsedLabel {
        switch parts.count {
        case 0:
            return ParsedLabel(appName: "Notification", title: "Notification", body: "", rawLabel: rawLabel)
        case 1:
            return ParsedLabel(appName: "Notification", title: parts[0], body: "", rawLabel: rawLabel)
        case 2:
            return ParsedLabel(appName: parts[0], title: parts[1], body: "", rawLabel: rawLabel)
        default:
            return ParsedLabel(
                appName: parts[0],
                title: parts[1],
                body: parts.dropFirst(2).joined(separator: ", "),
                rawLabel: rawLabel
            )
        }
    }

    private static func trimmedNonEmpty(_ string: String?) -> String? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Fuzzy-filters notification entries using `FuzzyMatch`.
enum NotificationFilter {
    static func filter(_ items: [NotificationEntry], query: String) -> [NotificationEntry] {
        let prepared = FuzzyMatch.PreparedQuery(query)
        guard !prepared.isEmpty else { return items }

        struct Scored { let item: NotificationEntry; let score: Int; let index: Int }
        return items.enumerated()
            .compactMap { index, item -> Scored? in
                guard let score = FuzzyMatch.scoreWords(item.searchString, query: prepared) else { return nil }
                return Scored(item: item, score: score, index: index)
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.item)
    }
}

/// Notification-specific panel shortcuts handled via `FloatingPanelHost.onCustomKeyEvent`.
enum NotificationFinderKey: Equatable {
    case dismissSelected
    case customAction(Int)

    private static let relevantModifiers: NSEvent.ModifierFlags = [
        .command, .option, .shift, .control
    ]

    private static let digitKeyCodes: [UInt16: Int] = [
        18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8
    ]

    static func from(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil
    ) -> NotificationFinderKey? {
        let mods = modifiers.intersection(relevantModifiers)
        if mods == .control {
            if let char = charactersIgnoringModifiers?.lowercased(), char == "d" {
                return .dismissSelected
            }
            if charactersIgnoringModifiers == nil, keyCode == 2 {
                return .dismissSelected
            }
            return nil
        }
        if mods == .command {
            if keyCode == 51 {
                return .dismissSelected
            }
            if let char = charactersIgnoringModifiers,
               let digit = Int(char), (1...9).contains(digit) {
                return .customAction(digit - 1)
            }
            if charactersIgnoringModifiers == nil, let index = digitKeyCodes[keyCode] {
                return .customAction(index)
            }
        }
        return nil
    }
}
