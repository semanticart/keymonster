import CoreGraphics
import XCTest
@testable import keymonster

final class HintGroupingTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let badgeSize = CGSize(width: 22, height: 18)

    private func group(_ anchors: [CGRect]) -> [HintGrouping.Group] {
        HintGrouping.groups(badgeSize: badgeSize, anchors: anchors, within: bounds)
    }

    /// A run of adjacent same-line characters, the text-jump crowding case.
    private func characterRun(_ count: Int) -> [CGRect] {
        (0..<count).map { CGRect(x: 100 + CGFloat($0) * 8, y: 300, width: 8, height: 14) }
    }

    func testLoneTargetGetsItsOwnBadgeAtItsCorner() {
        let anchor = CGRect(x: 100, y: 300, width: 8, height: 14)
        let groups = group([anchor])
        XCTAssertEqual(groups.count, 1)
        XCTAssertFalse(groups[0].isCluster)
        XCTAssertEqual(groups[0].members, [0])
        // The badge hangs above the target's top-left corner, leaving room for
        // the caret pointer between them.
        XCTAssertEqual(groups[0].badge.minX, anchor.minX, accuracy: 0.01)
        XCTAssertEqual(
            groups[0].badge.maxY, anchor.minY - HintGeometry.caretHeight, accuracy: 0.01
        )
    }

    func testFarApartTargetsStayUngrouped() {
        let anchors = [
            CGRect(x: 100, y: 100, width: 8, height: 14),
            CGRect(x: 400, y: 300, width: 8, height: 14)
        ]
        let groups = group(anchors)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
    }

    func testCrowdedRunSplitsIntoSeveralSmallClusters() {
        // Groups grow one merge at a time and stop as soon as their badge
        // stands clear, so a long crowded run breaks into a few small clusters
        // instead of accumulating into one giant one.
        let anchors = characterRun(6)
        let groups = group(anchors)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy(\.isCluster))
        XCTAssertEqual(groups.flatMap(\.members).sorted(), Array(0..<6))
        // Each cluster's area spans exactly its members and the badge hangs
        // off the area's corner.
        for grp in groups {
            let union = grp.members.dropFirst().reduce(anchors[grp.members[0]]) {
                $0.union(anchors[$1])
            }
            XCTAssertEqual(grp.area, union)
            XCTAssertEqual(grp.badge.minX, union.minX, accuracy: 0.01)
        }
    }

    func testRepeatedWordTargetsPairUpInsteadOfMergingIntoOne() {
        // Like hitting `h` over the text "hi hi hi hi": each badge collides
        // with its neighbor but not the one beyond, so the four targets settle
        // into two pairs rather than one group spanning the whole line.
        let anchors = (0..<4).map { CGRect(x: 100 + CGFloat($0) * 16, y: 300, width: 8, height: 14) }
        let groups = group(anchors)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.map(\.members), [[0, 1], [2, 3]])
        XCTAssertTrue(groups.allSatisfy(\.isCluster))
    }

    func testChainedCollisionsMergeUntilTheBadgeStandsClear() {
        // a collides with b, b with c — one cluster of three even though a and
        // c never touch directly: the pair's merged badge still lands on c's.
        let anchors = characterRun(3)
        let groups = group(anchors)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].members, [0, 1, 2])
    }

    func testSeparateCrowdsBecomeSeparateClusters() {
        let anchors = characterRun(3) + characterRun(3).map { $0.offsetBy(dx: 300, dy: 0) }
        let groups = group(anchors)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].members, [0, 1, 2])
        XCTAssertEqual(groups[1].members, [3, 4, 5])
    }

    func testNestedElementsWithSeparatedCornersGetSeparateBadges() {
        // Corner-anchored badges of a card and the button at its center hang at
        // different corners, so they stay individually labeled — no cluster.
        let card = CGRect(x: 100, y: 100, width: 300, height: 200)
        let button = CGRect(x: 220, y: 180, width: 80, height: 40)
        let groups = group([card, button])
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
    }

    func testElementsSharingACornerClusterUp() {
        // Nearly the same top-left corner: both badges want their natural spot
        // and land on top of each other — real crowding, so the pair collapses
        // into one green area label rather than badges escaping sideways.
        let outer = CGRect(x: 100, y: 100, width: 200, height: 120)
        let inner = CGRect(x: 104, y: 103, width: 60, height: 24)
        let groups = group([outer, inner])
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(groups[0].isCluster)
    }

    func testTopCornerNeighborsEscapeInsteadOfClustering() {
        // A help "?" and a close X stacked in a window's top-right corner: the
        // help badge flips below (no room above), landing right where the close
        // badge hangs. There's clear space around them, so both keep individual
        // labels instead of merging into a cluster.
        let help = CGRect(x: 770, y: 6, width: 17, height: 17)
        let close = CGRect(x: 760, y: 50, width: 17, height: 17)
        let groups = group([help, close])
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        XCTAssertFalse(groups[0].badge.insetBy(dx: -1, dy: -1).intersects(groups[1].badge))
        // The escaped badge found genuinely clear space: no badge covers
        // either element.
        for grp in groups {
            for anchor in [help, close] {
                XCTAssertFalse(grp.badge.intersects(anchor), "\(grp.badge) covers \(anchor)")
            }
        }
    }

    func testTightlyStackedPairKeepsBothLabelsByHangingTheLowerOneBelow() {
        // Rows 14pt apart: the second badge's natural spot lands on the first
        // badge. Free space sits under the second row, so it flips there.
        let upper = CGRect(x: 100, y: 200, width: 180, height: 12)
        let lower = CGRect(x: 100, y: 214, width: 180, height: 12)
        let groups = group([upper, lower])
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        XCTAssertGreaterThanOrEqual(groups[1].badge.minY, lower.maxY)
        XCTAssertLessThan(groups[0].badge.maxY, upper.minY)
    }

    func testStackedRowsEscapeToLeftColumnWithCompactBadges() {
        // 4 rows at 14pt pitch: enough height for compact 12pt left-column
        // badges, so all 4 keep individual labels instead of clustering.
        let rows = (0..<4).map { CGRect(x: 100, y: 200 + CGFloat($0) * 14, width: 180, height: 12) }
        let groups = group(rows)
        XCTAssertEqual(groups.count, 4)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        for (grp, row) in zip(groups, rows) {
            XCTAssertEqual(grp.badge.maxX, row.minX - HintGeometry.caretHeight, accuracy: 0.01)
            XCTAssertEqual(grp.badge.height, HintGeometry.minCompactBadgeHeight, accuracy: 0.01)
            XCTAssertFalse(grp.badge.intersects(row))
        }
        for (index, one) in groups.enumerated() {
            for other in groups[(index + 1)...] {
                XCTAssertFalse(one.badge.intersects(other.badge))
            }
        }
    }

    func testUltraTightStackedRowsStillCluster() {
        // 10pt pitch is smaller than the minimum compact badge + gap (14pt), so
        // left-column badges still collide and cluster.
        let rows = (0..<4).map { CGRect(x: 100, y: 200 + CGFloat($0) * 10, width: 180, height: 9) }
        let groups = group(rows)
        XCTAssertTrue(groups.contains { $0.isCluster })
        for (index, one) in groups.enumerated() {
            for other in groups[(index + 1)...] {
                XCTAssertFalse(one.badge.intersects(other.badge))
            }
        }
    }

    func testStackedPairStillClustersWhenSomethingSitsJustBelow() {
        // A 2-item stack stays on the above/below path; a wide unaligned
        // element sitting directly below blocks the lower badge's flip.
        let upper = CGRect(x: 100, y: 200, width: 180, height: 12)
        let lower = CGRect(x: 100, y: 214, width: 180, height: 12)
        let below = CGRect(x: 40, y: 232, width: 240, height: 12)
        let groups = group([upper, lower, below])
        XCTAssertTrue(groups.contains { $0.isCluster })
    }

    func testFinalBadgesNeverCollide() {
        // A tight grid of targets: whatever grouping falls out, the visible
        // badges must all stand clear of each other.
        let anchors = (0..<4).flatMap { row in
            (0..<5).map { column in
                CGRect(x: 100 + CGFloat(column) * 14, y: 100 + CGFloat(row) * 10, width: 10, height: 8)
            }
        }
        let groups = group(anchors)
        for (index, one) in groups.enumerated() {
            for other in groups[(index + 1)...] {
                XCTAssertFalse(
                    one.badge.intersects(other.badge),
                    "\(one.badge) overlaps \(other.badge)"
                )
            }
        }
        // And every target is accounted for exactly once.
        XCTAssertEqual(groups.flatMap(\.members).sorted(), Array(anchors.indices))
    }

    func testBadgesStayInsideBoundsEvenAtTheCorner() {
        let anchors = (0..<8).map { CGRect(x: CGFloat($0) * 6, y: 0, width: 8, height: 14) }
        for grp in group(anchors) {
            XCTAssertTrue(bounds.contains(grp.badge), "\(grp.badge) escapes bounds")
        }
    }

    func testViewportSpanningMembersKeepTheAreaNearTheirAnchors() {
        // Slack's date-divider hairlines: window-wide, a few points tall,
        // stacked too tightly for even compact side badges, so they cluster.
        // The area (the green wash, the zoom) must stay near the corner where
        // the labels sit, not span the whole window.
        let rows = [
            CGRect(x: 100, y: 300, width: 891, height: 9),
            CGRect(x: 100, y: 310, width: 891, height: 9),
            CGRect(x: 100, y: 320, width: 891, height: 9)
        ]
        let groups = group(rows)
        XCTAssertTrue(groups[0].isCluster)
        let area = groups[0].area
        // Still anchored where the badges collided, covering both corners…
        XCTAssertEqual(area.origin, rows[0].origin)
        XCTAssertEqual(area.maxY, rows[1].maxY)
        // …but only a couple of badge-widths of the members' huge frames —
        // about what the labels themselves cover, not what the frames do.
        XCTAssertLessThanOrEqual(area.width, badgeSize.width * 2)
        XCTAssertEqual(groups[0].badge.minX, area.minX, accuracy: 0.01)
    }

    func testGroupsWithLabelsMatchCounts() {
        let (groups, labels) = HintGrouping.groupsWithLabels(
            anchors: characterRun(6) + [CGRect(x: 500, y: 100, width: 8, height: 14)],
            within: bounds,
            badgeSize: { _ in self.badgeSize }
        )
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(labels.count, 3)
        XCTAssertEqual(Set(labels).count, 3)
    }
}

final class HintStackGroupingTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let badgeSize = CGSize(width: 22, height: 18)

    private func group(_ anchors: [CGRect]) -> [HintGrouping.Group] {
        HintGrouping.groups(badgeSize: badgeSize, anchors: anchors, within: bounds)
    }

    private func assertOutsideLeft(_ groups: [HintGrouping.Group], rows: [CGRect], height: CGFloat? = nil) {
        XCTAssertEqual(groups.count, rows.count)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        for (grp, row) in zip(groups, rows) {
            XCTAssertTrue(bounds.contains(grp.badge))
            XCTAssertEqual(grp.badge.maxX, row.minX - HintGeometry.caretHeight, accuracy: 0.01)
            if let height { XCTAssertEqual(grp.badge.height, height, accuracy: 0.01) }
        }
    }

    func testStackedLinksScaleBadgeHeightDynamicallyByPitch() {
        for (pitch, expectedHeight) in [(CGFloat(20), CGFloat(18)), (16, 14), (14, 12)] {
            let rows = (0..<4).map { CGRect(x: 100, y: 200 + CGFloat($0) * pitch, width: 220, height: 12) }
            assertOutsideLeft(group(rows), rows: rows, height: expectedHeight)
        }
    }

    func testStackedLinksMoveLeftEvenWhenOnlyOccludingRowAbove() {
        // 22pt pitch: preferred badges (18pt + 5pt caret = 23pt) don't touch,
        // yet each lower badge would sit on the row above it.
        let rows = (0..<4).map { CGRect(x: 100, y: 200 + CGFloat($0) * 22, width: 220, height: 14) }
        let groups = group(rows)
        assertOutsideLeft(groups, rows: rows)
        for grp in groups { XCTAssertFalse(rows.contains { grp.badge.intersects($0) }) }
    }

    func testFlushLeftWideStackedLinksClampInsideBoundsWithoutClustering() {
        for minX in [CGFloat(12), CGFloat(0)] {
            let rows = (0..<4).map { CGRect(x: minX, y: 200 + CGFloat($0) * 16, width: 240, height: 14) }
            let groups = group(rows)
            XCTAssertEqual(groups.count, 4, "minX \(minX)")
            XCTAssertTrue(groups.allSatisfy { !$0.isCluster }, "minX \(minX)")
            for grp in groups {
                XCTAssertTrue(bounds.contains(grp.badge))
                XCTAssertEqual(grp.badge.minX, bounds.minX, accuracy: 0.01)
            }
        }
    }

    func testFlushLeftNarrowStackedTargetsEscapeRightInsteadOfOverlapping() {
        let rows = (0..<4).map { CGRect(x: 4, y: 200 + CGFloat($0) * 16, width: 28, height: 14) }
        let groups = group(rows)
        XCTAssertEqual(groups.count, 4)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        for (grp, row) in zip(groups, rows) {
            XCTAssertEqual(grp.badge.minX, row.maxX + HintGeometry.caretHeight, accuracy: 0.01)
            XCTAssertFalse(grp.badge.intersects(row))
        }
    }

    func testTwoColumnStackedLinksGoLeftAndRightWithoutTouching() {
        let leftCol = (0..<4).map { CGRect(x: 100, y: 200 + CGFloat($0) * 16, width: 80, height: 14) }
        let rightCol = (0..<4).map { CGRect(x: 188, y: 200 + CGFloat($0) * 16, width: 80, height: 14) }
        let all = leftCol + rightCol
        let groups = group(all)
        XCTAssertEqual(groups.count, 8)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        for grp in groups {
            XCTAssertFalse(all.contains { grp.badge.intersects($0) })
        }
    }

    func testThreeColumnStackedLinksAllowMiddleInlineLeft() {
        let cols = [100, 188, 276].flatMap { xPos in
            (0..<4).map { CGRect(x: CGFloat(xPos), y: 200 + CGFloat($0) * 16, width: 80, height: 14) }
        }
        let groups = group(cols)
        XCTAssertEqual(groups.count, 12)
        XCTAssertTrue(groups.allSatisfy { !$0.isCluster })
        for index in 0..<4 {
            XCTAssertEqual(groups[index].badge.maxX, cols[index].minX - HintGeometry.caretHeight)
            XCTAssertEqual(groups[index + 4].badge.minX, cols[index + 4].minX)
            XCTAssertEqual(groups[index + 8].badge.minX, cols[index + 8].maxX + HintGeometry.caretHeight)
        }
    }

    func testTopEdgeStackedRowsPlaceInsideBoundsInLeftColumn() {
        let rows = (0..<4).map { CGRect(x: 100, y: 2 + CGFloat($0) * 16, width: 200, height: 14) }
        assertOutsideLeft(group(rows), rows: rows)
    }

    func testRaggedIndentListFormsOneLeftStack() {
        let indents: [CGFloat] = [100, 100, 108, 108]
        let rows = indents.enumerated().map { idx, xPos in
            CGRect(x: xPos, y: 200 + CGFloat(idx) * 16, width: 200, height: 14)
        }
        assertOutsideLeft(group(rows), rows: rows)
    }

    func testCenteredTextJumpDoesNotUseSideStacks() {
        let glyphs = (0..<4).map { CGRect(x: 100, y: 200 + CGFloat($0) * 14, width: 8, height: 12) }
        let groups = HintGrouping.groups(badgeSize: badgeSize, anchors: glyphs, within: bounds, alignment: .centered)
        XCTAssertTrue(groups.contains { $0.isCluster })
    }
}

final class HintZoomTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let badgeSize = CGSize(width: 22, height: 18)

    private func layout(area: CGRect, members: [CGRect]) -> HintZoom.Layout {
        HintZoom.layout(area: area, members: members, badgeSize: badgeSize, bounds: bounds)
    }

    func testPanelStaysInsideBoundsAndMagnifies() {
        let area = CGRect(x: 90, y: 290, width: 70, height: 30)
        let members = (0..<6).map { CGRect(x: 100 + CGFloat($0) * 8, y: 300, width: 8, height: 14) }
        let result = layout(area: area, members: members)
        XCTAssertTrue(bounds.contains(result.panel))
        XCTAssertGreaterThanOrEqual(result.scale, 2)
        XCTAssertTrue(result.panel.contains(result.canvas))
    }

    func testContentPreservesTheMembersArrangement() {
        let area = CGRect(x: 90, y: 290, width: 70, height: 30)
        let members = (0..<3).map { CGRect(x: 100 + CGFloat($0) * 20, y: 300, width: 8, height: 14) }
        let result = layout(area: area, members: members)
        for (member, content) in zip(members, result.content) {
            XCTAssertEqual(content.minX, result.canvas.minX + (member.minX - area.minX) * result.scale, accuracy: 0.01)
            XCTAssertEqual(content.width, member.width * result.scale, accuracy: 0.01)
        }
    }

    func testZoomBadgesNeverOverlapEvenWhenConcentric() {
        let area = CGRect(x: 100, y: 100, width: 120, height: 80)
        let members = [CGRect(x: 100, y: 100, width: 120, height: 80), CGRect(x: 140, y: 125, width: 40, height: 30)]
        let result = layout(area: area, members: members)
        XCTAssertFalse(result.badges[0].intersects(result.badges[1]))
        for badge in result.badges { XCTAssertTrue(result.panel.contains(badge), "\(badge) escapes the panel") }
    }

    func testCloseCharactersSpreadApartAtZoomScale() {
        let area = CGRect(x: 92, y: 292, width: 40, height: 30)
        let members = (0..<3).map { CGRect(x: 100 + CGFloat($0) * 8, y: 300, width: 8, height: 14) }
        let result = layout(area: area, members: members)
        for (index, one) in result.badges.enumerated() {
            for other in result.badges[(index + 1)...] { XCTAssertFalse(one.intersects(other)) }
        }
    }
}
