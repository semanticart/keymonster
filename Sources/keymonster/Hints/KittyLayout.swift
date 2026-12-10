import CoreGraphics
import Foundation

/// Resolves which kitty window to target in an active tab and where its grid
/// sits inside kitty's `AXTextArea`, from `kitten @ ls` JSON.
enum KittyLayout {
    struct PlacedWindow: Equatable {
        let id: Int?
        let groupID: Int?
        let columns: Int
        let lines: Int
        let cwd: String?
        let processPID: Int?
        let foregroundPIDs: [Int]
        let isFocused: Bool
        let isActive: Bool
        /// Normalized inside `(0, 0, 1, 1)` (top-left origin) of `AXTextArea`.
        let normalizedRect: CGRect

        var cellArea: Int { columns * lines }

        /// PIDs to inspect for `TIOCGWINSZ` cell-area pixel measurements.
        var ttyPIDs: [Int] {
            guard let processPID, !foregroundPIDs.contains(processPID) else { return foregroundPIDs }
            return foregroundPIDs + [processPID]
        }
    }

    private struct RawWindow {
        let id: Int?
        let columns: Int
        let lines: Int
        let cwd: String?
        let processPID: Int?
        let foregroundPIDs: [Int]
        let isFocused: Bool
        let isActive: Bool
    }

    private struct WindowGroup {
        let id: Int?
        let window: RawWindow
    }

    /// Maps a normalized `[0, 1]` sub-rect onto the actual `AXTextArea` frame.
    static func slotFrame(of normalizedRect: CGRect, in textArea: CGRect) -> CGRect {
        CGRect(
            x: textArea.minX + normalizedRect.minX * textArea.width,
            y: textArea.minY + normalizedRect.minY * textArea.height,
            width: normalizedRect.width * textArea.width,
            height: normalizedRect.height * textArea.height
        )
    }

    /// Picks the largest visible window in `tab` by cell area (`columns * lines`),
    /// breaking ties by focus, then active status, then earlier appearance.
    static func primaryWindow(inTab tab: [String: Any]) -> PlacedWindow? {
        guard let visible = visibleWindows(inTab: tab), !visible.isEmpty else { return nil }
        return visible.enumerated().max { lhs, rhs in
            if lhs.element.cellArea != rhs.element.cellArea {
                return lhs.element.cellArea < rhs.element.cellArea
            }
            if lhs.element.isFocused != rhs.element.isFocused {
                return !lhs.element.isFocused && rhs.element.isFocused
            }
            if lhs.element.isActive != rhs.element.isActive {
                return !lhs.element.isActive && rhs.element.isActive
            }
            return lhs.offset > rhs.offset
        }?.element
    }

    /// Computes normalized sub-rects for the visible windows of `tab`, or nil
    /// when a multi-window layout isn't recognized or lacks geometry metadata.
    static func visibleWindows(inTab tab: [String: Any]) -> [PlacedWindow]? {
        guard let rawDicts = tab["windows"] as? [[String: Any]], !rawDicts.isEmpty else { return nil }
        let rawWindows = rawDicts.compactMap(parseRawWindow)
        guard rawWindows.count == rawDicts.count else { return nil }

        let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        if rawWindows.count == 1 {
            return [placed(rawWindows[0], groupID: nil, rect: fullRect)]
        }

        let layoutState = tab["layout_state"] as? [String: Any]
        guard let groups = resolveGroups(inTab: tab, layoutState: layoutState, windows: rawWindows),
              !groups.isEmpty else { return nil }

        if groups.count == 1 {
            return [placed(groups[0].window, groupID: groups[0].id, rect: fullRect)]
        }

        let rawLayout = (tab["layout"] as? String) ?? (layoutState?["class"] as? String)
        guard let layoutName = rawLayout?.lowercased() else { return nil }
        return placeLayout(layoutName, groups: groups, tab: tab, layoutState: layoutState, rect: fullRect)
    }

    // MARK: - Parsing

    private static func parseRawWindow(_ dict: [String: Any]) -> RawWindow? {
        guard let columns = dict["columns"] as? Int, let lines = dict["lines"] as? Int,
              columns > 0, lines > 0 else { return nil }
        let foregroundPIDs = ((dict["foreground_processes"] as? [[String: Any]]) ?? [])
            .compactMap { $0["pid"] as? Int }
        return RawWindow(
            id: dict["id"] as? Int,
            columns: columns,
            lines: lines,
            cwd: dict["cwd"] as? String,
            processPID: dict["pid"] as? Int,
            foregroundPIDs: foregroundPIDs,
            isFocused: (dict["is_focused"] as? Bool) ?? false,
            isActive: (dict["is_active"] as? Bool) ?? false
        )
    }

    private static func placed(_ window: RawWindow, groupID: Int?, rect: CGRect) -> PlacedWindow {
        PlacedWindow(
            id: window.id,
            groupID: groupID,
            columns: window.columns,
            lines: window.lines,
            cwd: window.cwd,
            processPID: window.processPID,
            foregroundPIDs: window.foregroundPIDs,
            isFocused: window.isFocused,
            isActive: window.isActive,
            normalizedRect: rect
        )
    }

    private static func resolveGroups(
        inTab tab: [String: Any], layoutState: [String: Any]?, windows: [RawWindow]
    ) -> [WindowGroup]? {
        var windowsByID: [Int: RawWindow] = [:]
        for window in windows {
            if let windowID = window.id { windowsByID[windowID] = window }
        }
        let specs = groupSpecs(inTab: tab, layoutState: layoutState)
        if !specs.isEmpty {
            let resolved = specs.compactMap { spec -> WindowGroup? in
                let members = spec.windowIDs.compactMap { windowsByID[$0] }
                guard let chosen = preferredMember(in: members) else { return nil }
                return WindowGroup(id: spec.id, window: chosen)
            }
            return resolved.isEmpty ? nil : resolved
        }
        guard windows.allSatisfy({ $0.id != nil }) else { return nil }
        return windows.map { WindowGroup(id: $0.id, window: $0) }
    }

    private static func groupSpecs(
        inTab tab: [String: Any], layoutState: [String: Any]?
    ) -> [(id: Int?, windowIDs: [Int])] {
        if let rawGroups = tab["groups"] as? [[String: Any]] {
            return rawGroups.compactMap { group in
                guard let ids = group["windows"] as? [Int], !ids.isEmpty else { return nil }
                return (group["id"] as? Int, ids)
            }
        }
        if let allWindows = layoutState?["all_windows"] as? [String: Any],
           let rawGroups = allWindows["window_groups"] as? [[String: Any]] {
            return rawGroups.compactMap { group in
                guard let ids = group["window_ids"] as? [Int], !ids.isEmpty else { return nil }
                return (group["id"] as? Int, ids)
            }
        }
        return []
    }

    private static func preferredMember(in members: [RawWindow]) -> RawWindow? {
        members.first(where: \.isFocused) ?? members.first(where: \.isActive) ?? members.last
    }
}

// MARK: - Layout Solvers

extension KittyLayout {
    private static func placeLayout(
        _ layoutName: String,
        groups: [WindowGroup],
        tab: [String: Any],
        layoutState: [String: Any]?,
        rect: CGRect
    ) -> [PlacedWindow]? {
        switch layoutName {
        case "stack":
            return placeStack(groups: groups, rect: rect)
        case "splits":
            return placeSplits(groups: groups, pairsNode: layoutState?["pairs"], rect: rect)
        case "horizontal":
            let weights = distributeBiases(count: groups.count, biasedMap: layoutState?["biased_map"])
            return placeAlongAxis(groups: groups, weights: weights, horizontal: true, rect: rect)
        case "vertical":
            let weights = distributeBiases(count: groups.count, biasedMap: layoutState?["biased_map"])
            return placeAlongAxis(groups: groups, weights: weights, horizontal: false, rect: rect)
        case "tall", "fat":
            return placeTallOrFat(
                groups: groups, isTall: layoutName == "tall", tab: tab, layoutState: layoutState, rect: rect
            )
        case "grid":
            return placeGrid(groups: groups, layoutState: layoutState, rect: rect)
        default:
            return nil
        }
    }

    private static func placeStack(groups: [WindowGroup], rect: CGRect) -> [PlacedWindow] {
        let chosen = groups.first(where: { $0.window.isFocused })
            ?? groups.first(where: { $0.window.isActive })
            ?? groups[0]
        return [placed(chosen.window, groupID: chosen.id, rect: rect)]
    }

    private static func placeSplits(groups: [WindowGroup], pairsNode: Any?, rect: CGRect) -> [PlacedWindow]? {
        guard let pairsNode else { return nil }
        var rectsByGroup: [Int: CGRect] = [:]
        guard walkPairs(pairsNode, in: rect, into: &rectsByGroup) else { return nil }
        let result = groups.compactMap { group -> PlacedWindow? in
            guard let groupID = group.id, let slot = rectsByGroup[groupID] else { return nil }
            return placed(group.window, groupID: groupID, rect: slot)
        }
        return result.isEmpty ? nil : result
    }

    private static func walkPairs(_ node: Any, in rect: CGRect, into rectsByGroup: inout [Int: CGRect]) -> Bool {
        if let groupID = node as? Int {
            rectsByGroup[groupID] = rect
            return true
        }
        guard let dict = node as? [String: Any] else { return false }
        let one = dict["one"]
        let two = dict["two"]
        if let first = one, two == nil { return walkPairs(first, in: rect, into: &rectsByGroup) }
        if let second = two, one == nil { return walkPairs(second, in: rect, into: &rectsByGroup) }
        guard let first = one, let second = two else { return false }

        let horizontal = (dict["horizontal"] as? Bool) ?? true
        let bias = CGFloat(min(max(doubleValue(dict["bias"]) ?? 0.5, 0.01), 0.99))
        let (firstRect, secondRect) = split(rect, horizontal: horizontal, firstFraction: bias)
        return walkPairs(first, in: firstRect, into: &rectsByGroup)
            && walkPairs(second, in: secondRect, into: &rectsByGroup)
    }

    private static func placeAlongAxis(
        groups: [WindowGroup], weights: [CGFloat], horizontal: Bool, rect: CGRect
    ) -> [PlacedWindow] {
        var offset: CGFloat = 0
        return zip(groups, weights).map { group, weight in
            let slot: CGRect
            if horizontal {
                slot = CGRect(x: rect.minX + offset * rect.width, y: rect.minY,
                              width: weight * rect.width, height: rect.height)
            } else {
                slot = CGRect(x: rect.minX, y: rect.minY + offset * rect.height,
                              width: rect.width, height: weight * rect.height)
            }
            offset += weight
            return placed(group.window, groupID: group.id, rect: slot)
        }
    }

    private static func placeTallOrFat(
        groups: [WindowGroup], isTall: Bool, tab: [String: Any], layoutState: [String: Any]?, rect: CGRect
    ) -> [PlacedWindow] {
        let opts = (tab["layout_opts"] as? [String: Any]) ?? (layoutState?["opts"] as? [String: Any]) ?? [:]
        let fullSize = max(1, (opts["full_size"] as? Int) ?? 1)
        let mirrored = parseBool(opts["mirrored"])

        if groups.count <= fullSize {
            let weights = Array(repeating: 1.0 / CGFloat(groups.count), count: groups.count)
            return placeAlongAxis(groups: groups, weights: weights, horizontal: isTall, rect: rect)
        }

        let mainBiasArray = (layoutState?["main_bias"] as? [Any])?.compactMap(doubleValue)
        let defaultBias = Double((opts["bias"] as? Int) ?? 50) / 100.0
        let rawMain = mainBiasArray?.first ?? defaultBias
        let mainFraction = CGFloat(min(max(rawMain, 0.01), 0.99))

        let (mainRect, stackRect): (CGRect, CGRect)
        if mirrored {
            let pair = split(rect, horizontal: isTall, firstFraction: 1 - mainFraction)
            stackRect = pair.0
            mainRect = pair.1
        } else {
            let pair = split(rect, horizontal: isTall, firstFraction: mainFraction)
            mainRect = pair.0
            stackRect = pair.1
        }

        let mainGroups = Array(groups.prefix(fullSize))
        let mainWeights = Array(repeating: 1.0 / CGFloat(mainGroups.count), count: mainGroups.count)
        let mainPlaced = placeAlongAxis(groups: mainGroups, weights: mainWeights, horizontal: isTall, rect: mainRect)

        let stackGroups = Array(groups.dropFirst(fullSize))
        let stackWeights = distributeBiases(count: stackGroups.count, biasedMap: layoutState?["biased_map"])
        let stackPlaced = placeAlongAxis(
            groups: stackGroups, weights: stackWeights, horizontal: !isTall, rect: stackRect
        )
        return mainPlaced + stackPlaced
    }

    private static func placeGrid(
        groups: [WindowGroup], layoutState: [String: Any]?, rect: CGRect
    ) -> [PlacedWindow] {
        let count = groups.count
        let numCols = count == 1 ? 1 : (count <= 5 ? 2 : min(5, Int(ceil(sqrt(Double(count))))))
        let numRows = count / numCols
        let specialRows = count - numRows * (numCols - 1)
        let specialCol = specialRows == numRows ? 0 : numCols - 1
        let colWidths = distributeBiases(count: numCols, biasedMap: layoutState?["biased_cols"])

        var result: [PlacedWindow] = []
        var cursor = 0
        var offsetX: CGFloat = 0
        for col in 0..<numCols {
            let colWidth = colWidths[col] * rect.width
            let rowsInCol = col == specialCol ? specialRows : numRows
            guard rowsInCol > 0 else {
                offsetX += colWidth
                continue
            }
            let slice = Array(groups[cursor..<min(cursor + rowsInCol, count)])
            cursor += slice.count
            let rowWeights = distributeBiases(count: slice.count, biasedMap: layoutState?["biased_rows"])
            let colRect = CGRect(x: rect.minX + offsetX, y: rect.minY, width: colWidth, height: rect.height)
            result += placeAlongAxis(groups: slice, weights: rowWeights, horizontal: false, rect: colRect)
            offsetX += colWidth
        }
        return result
    }

    // MARK: - Math Helpers

    private static func split(_ rect: CGRect, horizontal: Bool, firstFraction: CGFloat) -> (CGRect, CGRect) {
        if horizontal {
            let firstWidth = rect.width * firstFraction
            return (
                CGRect(x: rect.minX, y: rect.minY, width: firstWidth, height: rect.height),
                CGRect(x: rect.minX + firstWidth, y: rect.minY, width: rect.width - firstWidth, height: rect.height)
            )
        }
        let firstHeight = rect.height * firstFraction
        return (
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: firstHeight),
            CGRect(x: rect.minX, y: rect.minY + firstHeight, width: rect.width, height: rect.height - firstHeight)
        )
    }

    private static func distributeBiases(count: Int, biasedMap: Any?) -> [CGFloat] {
        guard count > 0 else { return [] }
        guard count > 1 else { return [1] }
        var weights = Array(repeating: 1.0 / Double(count), count: count)
        for (idx, delta) in parseBiasedMap(biasedMap) where idx >= 0 && idx < count {
            let share = delta / Double(count - 1)
            for pos in 0..<count {
                weights[pos] += pos == idx ? delta : -share
            }
        }
        let clamped = weights.map { max($0, 0.01) }
        let total = clamped.reduce(0, +)
        return clamped.map { CGFloat($0 / total) }
    }

    private static func parseBiasedMap(_ value: Any?) -> [(Int, Double)] {
        if let stringMap = value as? [String: Any] {
            return stringMap.compactMap { key, raw in
                guard let idx = Int(key), let delta = doubleValue(raw) else { return nil }
                return (idx, delta)
            }
        }
        if let intMap = value as? [Int: Double] {
            return intMap.map { ($0.key, $0.value) }
        }
        return []
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    private static func parseBool(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let text = (value as? String)?.lowercased() {
            return text == "y" || text == "yes" || text == "true" || text == "1"
        }
        return false
    }
}
