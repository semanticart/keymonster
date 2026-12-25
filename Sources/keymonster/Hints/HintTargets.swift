import CoreGraphics

/// A file named in a terminal's output, handed to the user's script on commit.
struct FileTarget: Equatable {
    /// Absolute, and known to exist when it was found.
    let path: String
    let line: Int?
    let column: Int?
    /// Exact text (including any `:line[:column]` tail) as printed in the terminal.
    let printed: String?

    init(path: String, line: Int?, column: Int?, printed: String? = nil) {
        self.path = path
        self.line = line
        self.column = column
        self.printed = printed
    }

    var pathWithLocation: String {
        Self.formatLocation(path, line: line, column: column)
    }

    static func formatLocation(_ base: String, line: Int?, column: Int?) -> String {
        guard let line else { return base }
        if let column { return "\(base):\(line):\(column)" }
        return "\(base):\(line)"
    }
}

/// A `! command` suggested in a Claude Code transcript, typed into that
/// session's input box on commit.
struct BangTarget: Equatable {
    /// Without the leading `!`.
    let command: String
    /// The tmux pane it was read from; nil when kitty isn't running tmux.
    let paneID: String?
    /// The kitty window ID it was read from, when not inside tmux.
    let kittyWindowID: Int?

    init(command: String, paneID: String?, kittyWindowID: Int? = nil) {
        self.command = command
        self.paneID = paneID
        self.kittyWindowID = kittyWindowID
    }
}

/// An action offered by a Kitty hint provider on a matched terminal span.
struct ProviderAction: Equatable {
    enum Target: Equatable {
        case script(String)
        case url(String)
        case copy(String)
    }

    let actionKey: Character
    let actionLabel: String
    let subtitle: String?
    let target: Target
}

/// A custom match emitted by a Kitty hint provider script (e.g. a UUID or
/// ticket ID) on the terminal screen.
struct ProviderTarget: Equatable {
    let kind: String
    let value: String
    let summary: String
    let cwd: String?
    let defaultAction: ProviderAction.Target?
    let actions: [ProviderAction]
}

/// A clickable element found in the frontmost window.
struct HintTarget: Equatable {
    /// The element's visible frame in AX coordinates (global, top-left origin),
    /// already clipped to the window, so the center is a safe place to click.
    let frame: CGRect

    /// The element's AX role, when known — coalescing treats text inputs
    /// specially.
    let role: String?

    /// Set for a link found in a terminal's screen text: committing the hint
    /// opens this URL directly rather than clicking, so the pointer never moves.
    let linkURL: String?

    /// Set for a file path found in a terminal's screen text: committing the
    /// hint runs the user's file-path script on it.
    let file: FileTarget?

    /// Set for a `! command` found in a terminal's screen text: committing the
    /// hint types it into the input box, unsubmitted.
    let bang: BangTarget?

    /// Set for a custom match emitted by a Kitty hint provider script.
    let provider: ProviderTarget?

    /// The kitty window ID that produced this target, when known.
    let kittyWindowID: Int?

    init(
        frame: CGRect, role: String? = nil, linkURL: String? = nil, file: FileTarget? = nil,
        bang: BangTarget? = nil, provider: ProviderTarget? = nil, kittyWindowID: Int? = nil
    ) {
        self.frame = frame
        self.role = role
        self.linkURL = linkURL
        self.file = file
        self.bang = bang
        self.provider = provider
        self.kittyWindowID = kittyWindowID
    }

    /// Where a synthesized click should land. CGEvent uses the same top-left
    /// origin global space as AX, so no conversion is needed.
    var clickPoint: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

/// Heuristics for which AX elements deserve a hint. Pure so they're testable
/// without a live accessibility tree.
enum HintTargetFilter {
    /// Roles that are clickable by nature, even when the app doesn't list an
    /// explicit press action for them.
    static let clickableRoles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXComboBox",
        "AXTextField", "AXTextArea", "AXSlider", "AXIncrementor",
        "AXDisclosureTriangle", "AXColorWell", "AXRow"
    ]

    /// Actions that mark an otherwise-generic element (web `AXGroup`s, custom
    /// views) as clickable.
    static let clickableActions: Set<String> = [
        "AXPress", "AXOpen", "AXConfirm", "AXPick", "AXShowMenu"
    ]

    /// Roles where `AXShowMenu` alone usually indicates selectable text or a
    /// context menu (e.g. SwiftUI `.textSelection(.enabled)` / `.contextMenu`)
    /// rather than a click target. Primary actions like `AXPress` still make
    /// these roles clickable.
    static let showMenuIgnoredRoles: Set<String> = [
        "AXStaticText", "AXGroup", "AXHeading"
    ]

    static func isClickable(role: String?, actions: [String]) -> Bool {
        if let role, clickableRoles.contains(role) { return true }
        let allowShowMenu = role.map { !showMenuIgnoredRoles.contains($0) } ?? true
        return actions.contains { action in
            clickableActions.contains(action) && (action != "AXShowMenu" || allowShowMenu)
        }
    }

    /// Two frames that are really the same click: each one's center sits inside
    /// the other, and they overlap by at least half their combined footprint.
    /// That collapses a link and the padded wrapper around it, but keeps a
    /// large card and a small button inside it (tiny overlap ratio) distinct.
    static func isSameClick(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        guard lhs.contains(CGPoint(x: rhs.midX, y: rhs.midY)),
              rhs.contains(CGPoint(x: lhs.midX, y: lhs.midY)) else { return false }
        let intersection = lhs.intersection(rhs)
        let overlap = intersection.width * intersection.height
        let union = lhs.width * lhs.height + rhs.width * rhs.height - overlap
        return union > 0 && overlap / union >= 0.5
    }

    /// Text inputs stay hintable even when other targets sit inside their
    /// frame — dropping a search field because it contains a clear button
    /// would make the field itself unreachable.
    static let containerExemptRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// Drops targets that duplicate a click the user already has. Two passes:
    ///
    /// 1. Same-click twins — near-identical frames like a button and the padded
    ///    link around it — collapse to the smallest, whose center is inside
    ///    every wrapper, so clicking it presses them all.
    /// 2. Clickable containers — a sidebar row around its channel link, a
    ///    button around its icon image, a pressable card around its content —
    ///    are dropped whenever their frame wholly contains another surviving
    ///    target: the inner element is what the user means, and a container's
    ///    own center often lands on nothing visible at all. Text inputs are
    ///    exempt (see `containerExemptRoles`).
    ///
    /// Scan order is preserved for the survivors.
    static func coalesced(_ targets: [HintTarget]) -> [HintTarget] {
        let smallestFirst = targets.indices.sorted {
            targets[$0].frame.width * targets[$0].frame.height
                < targets[$1].frame.width * targets[$1].frame.height
        }
        var kept: [Int] = []
        for index in smallestFirst
        where !kept.contains(where: { isSameClick(targets[$0].frame, targets[index].frame) }) {
            kept.append(index)
        }

        let twins = kept.sorted().map { targets[$0] }
        return twins.filter { candidate in
            if let role = candidate.role, containerExemptRoles.contains(role) { return true }
            return !twins.contains { other in
                other != candidate && wrapsAround(candidate.frame, other.frame)
            }
        }
    }

    /// Whether `outer` is a container around `inner`: wholly contains it (with
    /// a point of slack for rounding) and is genuinely bigger — same-click
    /// twins have already been collapsed by the time this runs.
    private static func wrapsAround(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -1, dy: -1).contains(inner)
            && outer.width * outer.height > inner.width * inner.height
    }

    /// Whether an element's frame is worth hinting: actually on screen inside
    /// its window, big enough to click, and not a window-sized container.
    static func isVisible(frame: CGRect, within window: CGRect) -> Bool {
        guard frame.width >= 4, frame.height >= 4 else { return false }
        guard frame.intersects(window) else { return false }
        // Elements as big as the window itself (web areas, root groups) are
        // containers; a hint centered on them would be noise.
        if frame.width >= window.width * 0.95 && frame.height >= window.height * 0.95 {
            return false
        }
        return true
    }
}

enum HintGeometry {
    /// Height of the caret pointer drawn between a badge and what it labels.
    static let caretHeight: CGFloat = 5

    /// Smallest height a badge shrinks to when squeezed into a cramped vertical stack.
    static let minCompactBadgeHeight: CGFloat = 12

    /// How a badge lines up horizontally with what it labels.
    enum BadgeAlignment {
        /// Left edges flush. Right for hint mode, where the target is a button
        /// or link far wider than the badge: the label reads as belonging to
        /// the thing starting underneath it.
        case leading
        /// Centers match. Right for text jump, where the target is a single
        /// glyph a few points wide — a badge is ~18pt, so hanging it off the
        /// glyph's left edge leaves it visibly sitting a character to the
        /// right of the thing it points at.
        case centered

        /// The badge's left edge for a badge of `width` labeling `area`.
        func x(labeling area: CGRect, width: CGFloat) -> CGFloat {
            switch self {
            case .leading: return area.minX
            case .centered: return area.midX - width / 2
            }
        }
    }

    /// Where a badge of `size` prefers to sit for an element at `area`: hanging
    /// above the element, `alignment` deciding how it lines up horizontally,
    /// caret pointing down at it, so the label covers as little of the element
    /// as possible. Flips underneath the element when the top of `bounds`
    /// leaves no room, and is always kept inside `bounds`.
    static func badgeRect(
        _ size: CGSize, labeling area: CGRect, in bounds: CGRect,
        alignment: BadgeAlignment = .leading
    ) -> CGRect {
        var rect = CGRect(
            x: alignment.x(labeling: area, width: size.width),
            y: area.minY - size.height - caretHeight,
            width: size.width,
            height: size.height
        )
        if rect.minY < bounds.minY {
            rect.origin.y = area.maxY + caretHeight
        }
        rect.origin.x = min(max(rect.minX, bounds.minX), max(bounds.minX, bounds.maxX - rect.width))
        rect.origin.y = min(max(rect.minY, bounds.minY), max(bounds.minY, bounds.maxY - rect.height))
        return rect
    }

    /// The preferred badge spot followed by escape spots — below, left of, and
    /// right of the element — for when the preferred spot is taken by a
    /// neighbor's badge. An escape spot is offered only when it fits inside
    /// `bounds` on its own side of the element; clamping one back over the
    /// element would defeat the point.
    static func badgeCandidates(
        _ size: CGSize, labeling area: CGRect, in bounds: CGRect,
        alignment: BadgeAlignment = .leading
    ) -> [CGRect] {
        let preferred = badgeRect(size, labeling: area, in: bounds, alignment: alignment)
        let alignedX = alignment.x(labeling: area, width: size.width)
        let clampedX = min(max(alignedX, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let sideY = min(
            max(area.midY - size.height / 2, bounds.minY),
            max(bounds.minY, bounds.maxY - size.height)
        )
        let escapes = [
            CGRect(x: clampedX, y: area.maxY + caretHeight,
                   width: size.width, height: size.height),
            CGRect(x: area.minX - caretHeight - size.width, y: sideY,
                   width: size.width, height: size.height),
            CGRect(x: area.maxX + caretHeight, y: sideY,
                   width: size.width, height: size.height)
        ]
        return [preferred] + escapes.filter { bounds.contains($0) && $0 != preferred }
    }

    /// Side placement spots for a target in a vertical stack: outside-left
    /// first, falling back to edge-clamped left, outside-right, and
    /// inline-left. Inline overlap is permitted only for wide targets so
    /// short labels (`OK`) never get covered.
    static func sideCandidates(_ size: CGSize, labeling area: CGRect, in bounds: CGRect) -> [CGRect] {
        let sideY = min(
            max(area.midY - size.height / 2, bounds.minY),
            max(bounds.minY, bounds.maxY - size.height)
        )
        func rect(atX originX: CGFloat) -> CGRect {
            CGRect(x: originX, y: sideY, width: size.width, height: size.height)
        }
        func allowsInlineOverlap(_ rect: CGRect) -> Bool {
            let overlap = max(0, rect.maxX - area.minX)
            return overlap == 0 || (area.width >= size.width * 2 && overlap <= area.width * 0.45)
        }

        let outsideLeft = rect(atX: area.minX - caretHeight - size.width)
        let outsideRight = rect(atX: area.maxX + caretHeight)
        let clampedLeft = rect(atX: max(bounds.minX, area.minX - size.width))
        let inlineLeft = rect(atX: area.minX)

        var candidates: [CGRect] = [outsideLeft]
        if outsideLeft.minX < bounds.minX && allowsInlineOverlap(clampedLeft) {
            candidates.append(clampedLeft)
        }
        if area.width <= size.width * 12 {
            candidates.append(outsideRight)
        }
        if allowsInlineOverlap(inlineLeft) {
            candidates.append(inlineLeft)
        }
        candidates.append(outsideRight)

        var unique: [CGRect] = []
        for candidate in candidates where bounds.contains(candidate) && !unique.contains(candidate) {
            unique.append(candidate)
        }
        return unique
    }

    /// The frame among `frames` sharing the most area with `rect` — which
    /// screen a window is on, say — or nil when none overlap it.
    static func bestContainer(for rect: CGRect, among frames: [CGRect]) -> CGRect? {
        func overlap(_ frame: CGRect) -> CGFloat {
            let shared = rect.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let best = frames.max(by: { overlap($0) < overlap($1) }),
              overlap(best) > 0 else { return nil }
        return best
    }

    /// AX reports global frames with a top-left origin; Cocoa windows use a
    /// bottom-left origin anchored to the primary screen. Converts between the
    /// two given the primary screen's height.
    static func cocoaRect(fromAX rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}
