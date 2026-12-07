import CoreGraphics

/// Groups hint targets whose labels would sit too close to read. An isolated
/// target keeps a normal label by its top-left corner; a target whose preferred
/// label spot is taken may escape to clear space beside its element; targets
/// whose labels still collide merge into one group represented by a single
/// green area label. Picking a group's label zooms into its area, where the
/// members get normal labels again.
enum HintGrouping {
    struct Group: Equatable {
        /// Indices into the original target list, ascending.
        let members: [Int]
        /// What the green wash covers and a zoomed view magnifies: the union
        /// of the members' frames, each clipped to a neighborhood of its badge
        /// anchor (see `areaReach`) so one oversized member can't stretch the
        /// area far past where the labels actually sit.
        let area: CGRect
        /// Where the group's one badge is drawn: hanging off `area`'s top-left
        /// corner (or escaped nearby), kept inside `bounds`.
        let badge: CGRect
        /// More than one member: drawn green, and its label opens the zoom.
        var isCluster: Bool { members.count > 1 }
    }

    /// Minimum clear space between badges before they count as colliding.
    private static let gap: CGFloat = 2

    /// How much of a member's frame, in badge-sizes from its top-left corner,
    /// counts toward its group's `area`. The area marks where the members'
    /// labels crowd — badges anchor at that corner — so it wants the labels'
    /// own footprint plus a sliver of the element for context, not the full
    /// frame: a member many times bigger than a badge (Slack's window-wide
    /// divider hairlines, say) would drag the wash and the zoom across the
    /// whole window even though its label sits in one corner of it.
    private static let areaReach: CGFloat = 2

    /// Groups `anchors` so no two badges collide. Starts with one group per
    /// anchor, places badges (escaping to free spots where possible), and
    /// repeatedly merges groups whose badges still touch until every badge
    /// stands clear. Merging is incremental — one partner per group per pass,
    /// with badges re-placed in between — so a group only absorbs a neighbor
    /// while its own badge still collides: a long chain of crowded targets
    /// settles into several small clusters instead of accumulating into one
    /// giant one. Groups come out ordered by their first member. `bounds` is
    /// where badges may go — typically the screen, so a badge for an element at
    /// the window's edge can hang just outside the window.
    static func groups(
        badgeSize: CGSize, anchors: [CGRect], within bounds: CGRect,
        alignment: HintGeometry.BadgeAlignment = .leading
    ) -> [Group] {
        var members: [[Int]] = anchors.indices.map { [$0] }
        var areas: [CGRect] = anchors
        while true {
            let badges = placedBadges(badgeSize, areas: areas, in: bounds, alignment: alignment)
            guard let merged = mergingCollisions(members: members, areas: areas, badges: badges)
            else {
                return zip(members, badges).map { group, badge in
                    Group(
                        members: group,
                        area: displayArea(of: group, anchors: anchors, badgeSize: badgeSize),
                        badge: badge
                    )
                }
            }
            (members, areas) = merged
        }
    }

    /// Groups plus their labels. Label length depends on how many labels are
    /// needed, and badge width depends on label length, so when grouping
    /// changes the length (say 30 targets collapse into a dozen groups), the
    /// grouping is redone at the right size.
    static func groupsWithLabels(
        anchors: [CGRect], within bounds: CGRect, badgeSize: (Int) -> CGSize,
        alignment: HintGeometry.BadgeAlignment = .leading
    ) -> (groups: [Group], labels: [String]) {
        let guessed = HintLabels.labelLength(for: anchors.count)
        var result = groups(
            badgeSize: badgeSize(guessed), anchors: anchors, within: bounds, alignment: alignment
        )
        let actual = HintLabels.labelLength(for: result.count)
        if actual != guessed {
            result = groups(
                badgeSize: badgeSize(actual), anchors: anchors, within: bounds, alignment: alignment
            )
        }
        return (result, HintLabels.labels(count: result.count))
    }

    /// A group's displayed area. Badge placement works on full frames; only
    /// the reported area clips each member to `areaReach` badge-sizes from its
    /// top-left corner. The clipped union keeps every member's corner (and so
    /// the same top-left the group's badge hangs off) — it just stops short of
    /// an oversized member's far edges.
    private static func displayArea(
        of group: [Int], anchors: [CGRect], badgeSize: CGSize
    ) -> CGRect {
        group.map { index in
            let frame = anchors[index]
            return frame.intersection(CGRect(
                x: frame.minX,
                y: frame.minY,
                width: badgeSize.width * areaReach,
                height: badgeSize.height * areaReach
            ))
        }.reduce(CGRect.null) { $0.union($1) }
    }

    /// One badge spot per area. Badges collide for two very different reasons,
    /// treated differently:
    ///
    /// - Real density — badges at their natural spot (above their element)
    ///   overlapping because the elements crowd. These stay put and the caller
    ///   merges them into a cluster.
    /// - Bounds displacement — a badge pushed off its natural spot (flipped
    ///   below at the top edge, clamped sideways at a corner) landing on a
    ///   neighbor's badge the elements' spacing never asked for. These may
    ///   escape to a nearby spot that is free, covers no element, and takes no
    ///   spot another badge prefers; only when no such gap exists do they
    ///   cluster. Displaced badges place last, so they yield to natural ones.
    ///
    /// Two vertical-density cases get a second chance:
    /// - A 3+ item vertical stack whose above-badges collide or cover the row
    ///   above moves as a whole column to the side (outside-left first,
    ///   shrinking badge height dynamically down to `minCompactBadgeHeight` to
    ///   match the row pitch).
    /// - A 2-item vertical stack keeps the lower badge hung below its element
    ///   when space under it is clear.
    private static func placedBadges(
        _ size: CGSize, areas: [CGRect], in bounds: CGRect,
        alignment: HintGeometry.BadgeAlignment
    ) -> [CGRect] {
        let preferred = areas.map {
            HintGeometry.badgeRect(size, labeling: $0, in: bounds, alignment: alignment)
        }
        let stacks = verticalStacks(size, areas: areas, alignment: alignment)
        let inStack = Set(stacks.flatMap { $0 })
        let displaced = areas.indices.map { index in
            !inStack.contains(index) && preferred[index].origin != naturalAbove(
                size, labeling: areas[index], alignment: alignment
            ).origin
        }
        let stacked = areas.indices.map { index in
            !inStack.contains(index) && !displaced[index] && areas.indices.contains { other in
                !inStack.contains(other) && !displaced[other]
                    && areas[index].minY >= areas[other].maxY
                    && preferred[index].insetBy(dx: -gap / 2, dy: -gap / 2)
                        .intersects(preferred[other])
            }
        }
        let movable = areas.indices.map { displaced[$0] || stacked[$0] }
        let taken = areas.indices.compactMap {
            (inStack.contains($0) || movable[$0]) ? nil : preferred[$0]
        }
        var placement = Placement(
            areas: areas, bounds: bounds, alignment: alignment,
            preferred: preferred, inStack: inStack, placed: preferred, taken: taken
        )
        for chain in stacks {
            placement.placeSideStack(chain, size: stackBadgeSize(size, for: chain, areas: areas))
        }
        for index in areas.indices where movable[index] {
            placement.placeMovable(index, stacked: stacked[index], size: size)
        }
        return placement.placed
    }

    private static func isFree(_ candidate: CGRect, avoiding placed: [CGRect]) -> Bool {
        let padded = candidate.insetBy(dx: -gap / 2, dy: -gap / 2)
        return placed.allSatisfy { !padded.intersects($0) }
    }

    /// One merge pass: pairs each colliding group with at most one partner (its
    /// first colliding neighbor), or returns nil when no badges collide and the
    /// layout is done. Merging whole chains at once would swallow every target
    /// in a crowded row into a single group; pairing lets the caller re-place
    /// badges between passes, so groups stop growing the moment their badges
    /// stand clear. Each pass with a collision strictly shrinks the group
    /// count, so the caller's loop terminates.
    private static func mergingCollisions(
        members: [[Int]], areas: [CGRect], badges: [CGRect]
    ) -> (members: [[Int]], areas: [CGRect])? {
        var partner: [Int: Int] = [:]
        var matched: Set<Int> = []
        for lhs in badges.indices where !matched.contains(lhs) {
            let padded = badges[lhs].insetBy(dx: -gap / 2, dy: -gap / 2)
            guard let rhs = badges.indices.first(where: { rhs in
                rhs > lhs && !matched.contains(rhs) && padded.intersects(badges[rhs])
            }) else { continue }
            partner[lhs] = rhs
            matched.insert(lhs)
            matched.insert(rhs)
        }
        guard !partner.isEmpty else { return nil }

        // Absorbed partners vanish into the lhs slot, which keeps its position,
        // so first-member order is preserved.
        let absorbed = Set(partner.values)
        var mergedMembers: [[Int]] = []
        var mergedAreas: [CGRect] = []
        for index in badges.indices where !absorbed.contains(index) {
            if let rhs = partner[index] {
                mergedMembers.append((members[index] + members[rhs]).sorted())
                mergedAreas.append(areas[index].union(areas[rhs]))
            } else {
                mergedMembers.append(members[index])
                mergedAreas.append(areas[index])
            }
        }
        return (mergedMembers, mergedAreas)
    }
}

private extension HintGrouping {
    struct Placement {
        let areas: [CGRect]
        let bounds: CGRect
        let alignment: HintGeometry.BadgeAlignment
        let preferred: [CGRect]
        let inStack: Set<Int>
        var placed: [CGRect]
        var taken: [CGRect]

        mutating func placeSideStack(_ chain: [Int], size: CGSize) {
            for index in chain {
                let candidates = HintGeometry.sideCandidates(size, labeling: areas[index], in: bounds)
                let spot = candidates.first { isSpotClear($0, for: index) } ?? preferred[index]
                placed[index] = spot
                taken.append(spot)
            }
        }

        mutating func placeMovable(_ index: Int, stacked: Bool, size: CGSize) {
            var candidates = HintGeometry.badgeCandidates(
                size, labeling: areas[index], in: bounds, alignment: alignment
            )
            // A stacked element only tries directly below: sideways escapes
            // would pull its label away from the element it names.
            if stacked {
                candidates = candidates.filter {
                    $0 == preferred[index] || $0.minY >= areas[index].maxY
                }
            }
            let spot = candidates.first { candidate in
                guard isFree(candidate, avoiding: taken) else { return false }
                if candidate == preferred[index] { return true }
                return avoidsOtherTargets(candidate, index: index)
            } ?? preferred[index]
            placed[index] = spot
            taken.append(spot)
        }

        private func isSpotClear(_ candidate: CGRect, for index: Int) -> Bool {
            isFree(candidate, avoiding: taken) && avoidsOtherTargets(candidate, index: index)
        }

        private func avoidsOtherTargets(_ candidate: CGRect, index: Int) -> Bool {
            !areas.indices.contains { other in
                other != index && (candidate.intersects(areas[other])
                    || (!inStack.contains(other) && candidate.intersects(preferred[other])))
            }
        }
    }

    static func naturalAbove(
        _ size: CGSize, labeling area: CGRect, alignment: HintGeometry.BadgeAlignment
    ) -> CGRect {
        CGRect(
            x: alignment.x(labeling: area, width: size.width),
            y: area.minY - size.height - HintGeometry.caretHeight,
            width: size.width,
            height: size.height
        )
    }

    /// Finds linear chains of 3+ vertically stacked targets whose natural above
    /// badges collide or cover the target above them.
    static func verticalStacks(
        _ size: CGSize, areas: [CGRect], alignment: HintGeometry.BadgeAlignment
    ) -> [[Int]] {
        guard alignment != .centered else { return [] }
        let above = areas.map { naturalAbove(size, labeling: $0, alignment: alignment) }
        let ordered = areas.indices.sorted {
            (areas[$0].minY, areas[$0].minX) < (areas[$1].minY, areas[$1].minX)
        }
        var predecessor: [Int: Int] = [:]
        for pos in ordered.indices {
            let lower = ordered[pos]
            if let upper = stackPredecessor(
                for: lower, among: ordered[..<pos], areas: areas, above: above
            ) {
                predecessor[lower] = upper
            }
        }
        return linearChains(
            predecessor: predecessor, ordered: ordered, areas: areas, above: above
        ).filter { $0.count >= 3 }
    }

    static func stackPredecessor(
        for lower: Int, among candidates: ArraySlice<Int>, areas: [CGRect], above: [CGRect]
    ) -> Int? {
        let minPitch = HintGeometry.minCompactBadgeHeight + gap
        var best: Int?
        for upper in candidates {
            guard areas[lower].minY >= areas[upper].maxY - 1,
                  areas[lower].midY - areas[upper].midY >= minPitch,
                  above[lower].minX - gap / 2 < above[upper].maxX,
                  above[upper].minX - gap / 2 < above[lower].maxX else { continue }
            let crowds = above[lower].insetBy(dx: -gap / 2, dy: -gap / 2).intersects(above[upper])
                || above[lower].intersects(areas[upper])
            guard crowds else { continue }
            if let current = best {
                let upperDist = abs(above[lower].minX - above[upper].minX)
                let currentDist = abs(above[lower].minX - above[current].minX)
                if areas[upper].maxY > areas[current].maxY
                    || (areas[upper].maxY == areas[current].maxY && upperDist < currentDist) {
                    best = upper
                }
            } else {
                best = upper
            }
        }
        return best
    }

    static func linearChains(
        predecessor: [Int: Int], ordered: [Int], areas: [CGRect], above: [CGRect]
    ) -> [[Int]] {
        var successor: [Int: Int] = [:]
        for lower in ordered {
            guard let upper = predecessor[lower] else { continue }
            if let existing = successor[upper] {
                let lowerDelta = abs(above[lower].minX - above[upper].minX)
                let existingDelta = abs(above[existing].minX - above[upper].minX)
                let closer = areas[lower].minY < areas[existing].minY
                    || (areas[lower].minY == areas[existing].minY && lowerDelta < existingDelta)
                if !closer { continue }
            }
            successor[upper] = lower
        }
        let hasPredecessor = Set(successor.values)
        var chains: [[Int]] = []
        for start in ordered where !hasPredecessor.contains(start) {
            var chain = [start]
            while let next = successor[chain.last!] {
                chain.append(next)
            }
            chains.append(chain)
        }
        return chains
    }

    static func stackBadgeSize(
        _ size: CGSize, for chain: [Int], areas: [CGRect]
    ) -> CGSize {
        let minStep = zip(chain, chain.dropFirst())
            .map { areas[$1].midY - areas[$0].midY }
            .min() ?? size.height
        let height = min(size.height, max(HintGeometry.minCompactBadgeHeight, floor(minStep - gap)))
        return CGSize(width: size.width, height: height)
    }
}
