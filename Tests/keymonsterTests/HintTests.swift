import CoreGraphics
import XCTest
@testable import keymonster

final class HintLabelsTests: XCTestCase {
    func testLabelsAreDistinctTwoLetterPairs() {
        let labels = HintLabels.labels(count: 200)
        XCTAssertEqual(labels.count, 200)
        XCTAssertEqual(Set(labels).count, 200)
        XCTAssertTrue(labels.allSatisfy { $0.count == 2 })
    }

    func testHomeRowPairsComeFirst() {
        let homeRow = Set("asdfghjkl")
        // 9 home-row letters → 81 pure home-row pairs, and they must all come
        // before any pair touching another row.
        let labels = HintLabels.labels(count: 82)
        for label in labels.prefix(81) {
            XCTAssertTrue(label.allSatisfy { homeRow.contains($0) }, "\(label) should be home-row only")
        }
        XCTAssertFalse(labels[81].allSatisfy { homeRow.contains($0) })
    }

    func testCountIsCappedAtMaxCombinations() {
        XCTAssertEqual(HintLabels.labels(count: 10_000).count, HintLabels.maxCount)
        XCTAssertEqual(HintLabels.maxCount, 26 * 26)
    }

    func testZeroAndNegativeCounts() {
        XCTAssertTrue(HintLabels.labels(count: 0).isEmpty)
        XCTAssertTrue(HintLabels.labels(count: -1).isEmpty)
    }

    func testFewTargetsGetSingleLetterLabels() {
        let labels = HintLabels.labels(count: 5)
        XCTAssertEqual(labels.count, 5)
        XCTAssertEqual(Set(labels).count, 5)
        XCTAssertTrue(labels.allSatisfy { $0.count == 1 }, "few targets should resolve in one keystroke")
        // Home-row letters, cheapest first.
        XCTAssertEqual(labels, ["a", "s", "d", "f", "g"])
    }

    func testSingleLetterLabelsFillTheAlphabetBeforePairing() {
        // 26 targets still fit in one letter each; 27 tips over into pairs.
        XCTAssertTrue(HintLabels.labels(count: 26).allSatisfy { $0.count == 1 })
        XCTAssertTrue(HintLabels.labels(count: 27).allSatisfy { $0.count == 2 })
    }
}

final class HintSelectionTests: XCTestCase {
    private func selection(_ count: Int = 100) -> HintSelection {
        HintSelection(labels: HintLabels.labels(count: count))
    }

    func testTwoLettersResolveToAMatch() {
        var sel = selection()
        let labels = sel.labels
        guard case .pending(let matches) = sel.type(labels[5].first!) else {
            return XCTFail("first letter should be ambiguous")
        }
        XCTAssertGreaterThan(matches, 1)
        XCTAssertEqual(sel.type(labels[5].last!), .matched(index: 5))
    }

    func testUnknownPrefixIsRejectedAndNotRecorded() {
        // Enough labels to force two-letter pairs, so a first letter is a
        // non-terminal prefix rather than a whole label.
        var sel = selection(30)
        XCTAssertEqual(sel.type("z"), .rejected)
        XCTAssertEqual(sel.typed, "", "rejected letters must not advance the prefix")
        guard case .pending = sel.type("a") else {
            return XCTFail("'a' should be a prefix of several two-letter labels")
        }
        XCTAssertEqual(sel.typed, "a")
    }

    func testSingleLetterLabelResolvesInOneKeystroke() {
        // A handful of targets get one-letter labels: one press resolves it.
        var sel = selection(5)
        XCTAssertEqual(sel.type("a"), .matched(index: 0))
    }

    func testBackspaceUndoesALetter() {
        var sel = selection()
        _ = sel.type("a")
        XCTAssertEqual(sel.typed, "a")
        sel.backspace()
        XCTAssertEqual(sel.typed, "")
        sel.backspace() // extra backspaces are harmless
        XCTAssertEqual(sel.typed, "")
    }

    func testMatchIndexAlignsWithLabelOrder() {
        var sel = selection()
        let target = sel.labels[42]
        _ = sel.type(target.first!)
        XCTAssertEqual(sel.type(target.last!), .matched(index: 42))
    }
}

final class HintTargetFilterTests: XCTestCase {
    private let window = CGRect(x: 100, y: 100, width: 800, height: 600)

    func testClickableByRole() {
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXButton", actions: []))
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXLink", actions: []))
        XCTAssertFalse(HintTargetFilter.isClickable(role: "AXGroup", actions: []))
        XCTAssertFalse(HintTargetFilter.isClickable(role: nil, actions: []))
    }

    func testClickableByActionEvenForGenericRoles() {
        // Web pages mark clickable <div>s as AXGroup with an AXPress action.
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXGroup", actions: ["AXPress"]))
        XCTAssertTrue(HintTargetFilter.isClickable(role: nil, actions: ["AXShowMenu"]))
        XCTAssertFalse(HintTargetFilter.isClickable(role: "AXGroup", actions: ["AXScrollToVisible"]))
    }

    func testVisibleRequiresOverlapWithWindow() {
        XCTAssertTrue(HintTargetFilter.isVisible(
            frame: CGRect(x: 200, y: 200, width: 40, height: 20), within: window
        ))
        // Scrolled out of the window entirely.
        XCTAssertFalse(HintTargetFilter.isVisible(
            frame: CGRect(x: 200, y: 900, width: 40, height: 20), within: window
        ))
    }

    func testTinyElementsAreSkipped() {
        XCTAssertFalse(HintTargetFilter.isVisible(
            frame: CGRect(x: 200, y: 200, width: 2, height: 2), within: window
        ))
    }

    func testWindowSizedContainersAreSkipped() {
        XCTAssertFalse(HintTargetFilter.isVisible(frame: window, within: window))
        // Nearly window-sized (a web area) is also a container...
        XCTAssertFalse(HintTargetFilter.isVisible(
            frame: window.insetBy(dx: 5, dy: 5), within: window
        ))
        // ...but a full-width toolbar of modest height is a real target zone.
        XCTAssertTrue(HintTargetFilter.isVisible(
            frame: CGRect(x: 100, y: 100, width: 800, height: 40), within: window
        ))
    }

    func testClickPointIsFrameCenter() {
        let target = HintTarget(frame: CGRect(x: 10, y: 20, width: 30, height: 40))
        XCTAssertEqual(target.clickPoint, CGPoint(x: 25, y: 40))
    }

    func testPaddedWrapperIsTheSameClickAsItsContent() {
        let inner = CGRect(x: 100, y: 100, width: 80, height: 30)
        let wrapper = inner.insetBy(dx: -4, dy: -4)
        XCTAssertTrue(HintTargetFilter.isSameClick(inner, wrapper))
        XCTAssertTrue(HintTargetFilter.isSameClick(wrapper, inner))
    }

    func testSlightlyOffsetTwinsAreTheSameClick() {
        let lhs = CGRect(x: 100, y: 100, width: 80, height: 30)
        XCTAssertTrue(HintTargetFilter.isSameClick(lhs, lhs.offsetBy(dx: 3, dy: 2)))
    }

    func testSmallButtonInsideABigCardIsADistinctClick() {
        let card = CGRect(x: 100, y: 100, width: 300, height: 200)
        let button = CGRect(x: 220, y: 180, width: 80, height: 40)
        XCTAssertFalse(HintTargetFilter.isSameClick(card, button))
    }

    func testSideBySideNeighborsAreDistinctClicks() {
        let lhs = CGRect(x: 100, y: 100, width: 40, height: 30)
        XCTAssertFalse(HintTargetFilter.isSameClick(lhs, CGRect(x: 142, y: 100, width: 40, height: 30)))
    }

    func testCoalescingKeepsTheInnermostOfANest() {
        let button = CGRect(x: 100, y: 100, width: 80, height: 30)
        let targets = [
            HintTarget(frame: button.insetBy(dx: -8, dy: -8)),
            HintTarget(frame: button),
            HintTarget(frame: button.insetBy(dx: -4, dy: -4))
        ]
        XCTAssertEqual(HintTargetFilter.coalesced(targets), [HintTarget(frame: button)])
    }

    func testCoalescingDropsARowAroundItsLink() {
        let row = HintTarget(frame: CGRect(x: 0, y: 100, width: 250, height: 28), role: "AXRow")
        let link = HintTarget(frame: CGRect(x: 30, y: 102, width: 150, height: 24), role: "AXLink")
        XCTAssertEqual(HintTargetFilter.coalesced([row, link]), [link])
    }

    func testCoalescingDropsACardAroundItsButtons() {
        let card = HintTarget(frame: CGRect(x: 100, y: 100, width: 300, height: 200))
        let one = HintTarget(frame: CGRect(x: 120, y: 240, width: 80, height: 30))
        let two = HintTarget(frame: CGRect(x: 220, y: 240, width: 80, height: 30))
        XCTAssertEqual(HintTargetFilter.coalesced([card, one, two]), [one, two])
    }

    func testCoalescingKeepsATextFieldAroundItsClearButton() {
        let field = HintTarget(frame: CGRect(x: 100, y: 100, width: 220, height: 28), role: "AXTextField")
        let clear = HintTarget(frame: CGRect(x: 296, y: 106, width: 16, height: 16), role: "AXButton")
        XCTAssertEqual(HintTargetFilter.coalesced([field, clear]), [field, clear])
    }

    func testCoalescingLeavesDistinctTargetsAloneInOrder() {
        let targets = [
            HintTarget(frame: CGRect(x: 100, y: 100, width: 80, height: 30)),
            HintTarget(frame: CGRect(x: 220, y: 100, width: 80, height: 30)),
            HintTarget(frame: CGRect(x: 500, y: 100, width: 40, height: 30))
        ]
        XCTAssertEqual(HintTargetFilter.coalesced(targets), targets)
    }
}

final class HintGeometryTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let badgeSize = CGSize(width: 22, height: 18)

    func testBadgeHangsAboveTheElementsCorner() {
        let area = CGRect(x: 100, y: 300, width: 80, height: 30)
        let badge = HintGeometry.badgeRect(badgeSize, labeling: area, in: bounds)
        XCTAssertEqual(badge.minX, area.minX)
        XCTAssertEqual(badge.maxY, area.minY - HintGeometry.caretHeight)
    }

    func testBadgeFlipsBelowAtTheTopEdge() {
        let area = CGRect(x: 100, y: 0, width: 80, height: 30)
        let badge = HintGeometry.badgeRect(badgeSize, labeling: area, in: bounds)
        XCTAssertEqual(badge.minY, area.maxY + HintGeometry.caretHeight)
        XCTAssertTrue(bounds.contains(badge))
    }

    func testBadgeIsClampedIntoBounds() {
        let area = CGRect(x: 790, y: 300, width: 30, height: 30)
        let badge = HintGeometry.badgeRect(badgeSize, labeling: area, in: bounds)
        XCTAssertTrue(bounds.contains(badge))
    }

    @MainActor
    func testCaretPointsFromTheBadgeTowardTheElement() {
        let area = CGRect(x: 100, y: 300, width: 80, height: 30)
        let above = CGRect(x: 100, y: 277, width: 22, height: 18)
        let below = CGRect(x: 100, y: 335, width: 22, height: 18)
        XCTAssertEqual(HintOverlayView.caretDirection(from: above, toward: area), .downward)
        XCTAssertEqual(HintOverlayView.caretDirection(from: below, toward: area), .upward)
        let left = CGRect(x: 73, y: 306, width: 22, height: 18)
        let right = CGRect(x: 185, y: 306, width: 22, height: 18)
        XCTAssertEqual(HintOverlayView.caretDirection(from: left, toward: area), .rightward)
        XCTAssertEqual(HintOverlayView.caretDirection(from: right, toward: area), .leftward)
        // Clamped on top of the element: no pointer.
        XCTAssertEqual(
            HintOverlayView.caretDirection(from: above.offsetBy(dx: 0, dy: 30), toward: area),
            .hidden
        )
    }

    func testBadgeCandidatesOfferEscapesOnFreeSides() {
        let area = CGRect(x: 100, y: 300, width: 80, height: 30)
        let candidates = HintGeometry.badgeCandidates(badgeSize, labeling: area, in: bounds)
        // Preferred (above) first, then below, left, and right of the element.
        XCTAssertEqual(candidates.count, 4)
        XCTAssertEqual(candidates[0], HintGeometry.badgeRect(badgeSize, labeling: area, in: bounds))
        XCTAssertEqual(candidates[1].minY, area.maxY + HintGeometry.caretHeight)
        XCTAssertEqual(candidates[2].maxX, area.minX - HintGeometry.caretHeight)
        XCTAssertEqual(candidates[3].minX, area.maxX + HintGeometry.caretHeight)
        for candidate in candidates {
            XCTAssertTrue(bounds.contains(candidate))
        }
    }

    func testBadgeCandidatesDropEscapesThatDoNotFit() {
        // Flush against the left edge: no left escape; the preferred spot
        // (above) and the below/right escapes remain.
        let area = CGRect(x: 0, y: 300, width: 80, height: 30)
        let candidates = HintGeometry.badgeCandidates(badgeSize, labeling: area, in: bounds)
        XCTAssertEqual(candidates.count, 3)
        XCTAssertTrue(candidates.allSatisfy { bounds.contains($0) })
        XCTAssertFalse(candidates.contains { $0.maxX <= area.minX })
    }

    func testSideCandidatesOfferOutsideLeftClampedRightAndInlineInPriorityOrder() {
        let wide = CGRect(x: 100, y: 300, width: 300, height: 16)
        let wideCands = HintGeometry.sideCandidates(badgeSize, labeling: wide, in: bounds)
        XCTAssertEqual(wideCands.map(\.minX), [wide.minX - 5 - 22, wide.minX, wide.maxX + 5])
        let flushWide = CGRect(x: 12, y: 300, width: 220, height: 16)
        let flushCands = HintGeometry.sideCandidates(badgeSize, labeling: flushWide, in: bounds)
        XCTAssertEqual(flushCands.map(\.minX), [bounds.minX, flushWide.maxX + 5, flushWide.minX])
        let narrow = CGRect(x: 4, y: 300, width: 28, height: 16)
        let narrowCands = HintGeometry.sideCandidates(badgeSize, labeling: narrow, in: bounds)
        XCTAssertEqual(narrowCands.map(\.minX), [narrow.maxX + 5])
    }

    @MainActor
    func testBadgeMetricsFontStepsDownOnlyForCompactHeights() {
        for (height, pointSize) in [(CGFloat(18), CGFloat(12)), (15, 12), (14, 11), (12, 10)] {
            XCTAssertEqual(BadgeMetrics.font(forBadgeHeight: height).pointSize, pointSize)
        }
    }

    func testCenteredBadgeSitsOverTheMiddleOfWhatItLabels() {
        // A text-jump anchor: one glyph, far narrower than its badge. Left
        // aligning would leave the badge sitting most of a character to the
        // right of the thing it points at.
        let glyph = CGRect(x: 100, y: 300, width: 7, height: 16)
        let badge = HintGeometry.badgeRect(badgeSize, labeling: glyph, in: bounds, alignment: .centered)
        XCTAssertEqual(badge.midX, glyph.midX)
        XCTAssertEqual(badge.maxY, glyph.minY - HintGeometry.caretHeight)
        // Escapes line up the same way and stay inside bounds.
        let candidates = HintGeometry.badgeCandidates(
            badgeSize, labeling: glyph, in: bounds, alignment: .centered
        )
        XCTAssertEqual(candidates[0], badge)
        XCTAssertEqual(candidates[1].midX, glyph.midX)
        XCTAssertTrue(candidates.allSatisfy { bounds.contains($0) })
    }

    func testCenteredBadgesStillGroupAndStayClampedAtTheEdge() {
        // Centering may push a badge past the left edge; it clamps back in.
        let glyph = CGRect(x: 1, y: 300, width: 7, height: 16)
        let badge = HintGeometry.badgeRect(badgeSize, labeling: glyph, in: bounds, alignment: .centered)
        XCTAssertTrue(bounds.contains(badge))
        XCTAssertEqual(badge.minX, bounds.minX)
        // Grouping honors the alignment: two glyphs a badge-width apart don't
        // collide, and each badge centers on its own glyph.
        let glyphs = [glyph.offsetBy(dx: 200, dy: 0), glyph.offsetBy(dx: 200 + badgeSize.width + 4, dy: 0)]
        let groups = HintGrouping.groups(
            badgeSize: badgeSize, anchors: glyphs, within: bounds, alignment: .centered
        )
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].badge.midX, glyphs[0].midX)
        XCTAssertEqual(groups[1].badge.midX, glyphs[1].midX)
    }

    @MainActor
    func testCaretAimsAtNarrowTargetsAndHugsTheCornerOfWideOnes() {
        let badge = CGRect(x: 100, y: 280, width: 22, height: 18)
        // A glyph narrower than the badge: the pointer aims at its middle.
        let glyph = CGRect(x: 107, y: 300, width: 7, height: 16)
        XCTAssertEqual(HintOverlayView.caretAim(along: badge, at: glyph, halfBase: 4), glyph.midX)
        // A wide element: unchanged — the pointer stays in from the badge's
        // leading edge, over the element's own corner.
        let element = CGRect(x: 100, y: 300, width: 80, height: 30)
        XCTAssertEqual(HintOverlayView.caretAim(along: badge, at: element, halfBase: 4), badge.minX + 8)
        // A clamped badge can't put its pointer past its own rounded corner.
        let offGlyph = CGRect(x: 100, y: 300, width: 2, height: 16)
        XCTAssertEqual(
            HintOverlayView.caretAim(along: badge, at: offGlyph, halfBase: 4), badge.minX + 5
        )
    }

    func testBestContainerPicksTheFrameSharingTheMostArea() {
        let screens = [
            CGRect(x: 0, y: 0, width: 800, height: 600),
            CGRect(x: 800, y: 0, width: 800, height: 600)
        ]
        // A window straddling both screens, mostly on the second.
        let window = CGRect(x: 700, y: 100, width: 400, height: 300)
        XCTAssertEqual(HintGeometry.bestContainer(for: window, among: screens), screens[1])
        // Off every screen entirely: no container.
        XCTAssertNil(HintGeometry.bestContainer(
            for: window.offsetBy(dx: 2000, dy: 0), among: screens
        ))
    }

    func testAXToCocoaFlipsVertically() {
        // A 100pt-tall window whose top edge is 50pt below the top of a 1000pt
        // primary screen sits 850pt above the Cocoa origin.
        let axRect = CGRect(x: 40, y: 50, width: 300, height: 100)
        let cocoa = HintGeometry.cocoaRect(fromAX: axRect, primaryScreenHeight: 1000)
        XCTAssertEqual(cocoa, CGRect(x: 40, y: 850, width: 300, height: 100))
    }

    func testRoundTripsThroughTheFlip() {
        let axRect = CGRect(x: 12, y: 34, width: 56, height: 78)
        let once = HintGeometry.cocoaRect(fromAX: axRect, primaryScreenHeight: 900)
        let twice = HintGeometry.cocoaRect(fromAX: once, primaryScreenHeight: 900)
        XCTAssertEqual(twice, axRect)
    }
}

final class HintShortcutSettingsTests: XCTestCase {
    @MainActor
    func testHintShortcutsPersistAcrossInstances() {
        let suite = "hint-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.hintLeftShortcut = Shortcut(keyCode: 3, carbonModifiers: 0x0100)
        settings.hintRightShortcut = Shortcut(keyCode: 15, carbonModifiers: 0x0100 | 0x0200)

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.hintLeftShortcut, Shortcut(keyCode: 3, carbonModifiers: 0x0100))
        XCTAssertEqual(reloaded.hintRightShortcut, Shortcut(keyCode: 15, carbonModifiers: 0x0100 | 0x0200))

        reloaded.hintLeftShortcut = nil
        let cleared = AppSettings(defaults: defaults)
        XCTAssertNil(cleared.hintLeftShortcut)
        XCTAssertNotNil(cleared.hintRightShortcut)
    }
}
