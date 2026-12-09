import AppKit
import CoreGraphics
import XCTest

@testable import keymonster

@MainActor
final class HintIntentPopoverTests: XCTestCase {
    func testPopoverCardWidthStaysAtMinimumForShortContent() {
        let width = HintIntentPopoverLayout.cardWidth(
            headerWidth: 140, rowWidths: [180, 160], footerWidth: 150, boundsWidth: 800
        )
        XCTAssertEqual(width, HintIntentPopoverLayout.minCardWidth)
    }

    func testPopoverCardWidthExpandsToFitWidestContent() {
        let width = HintIntentPopoverLayout.cardWidth(
            headerWidth: 380, rowWidths: [200, 410], footerWidth: 150, boundsWidth: 800
        )
        XCTAssertEqual(width, 410 + HintIntentPopoverLayout.cardPadding * 2)
    }

    func testPopoverCardWidthCapsAtMaximumAndNarrowWindowBounds() {
        let maxCapped = HintIntentPopoverLayout.cardWidth(
            headerWidth: 900, rowWidths: [700], footerWidth: 150, boundsWidth: 1200
        )
        XCTAssertEqual(maxCapped, HintIntentPopoverLayout.maxCardWidth)

        let windowCapped = HintIntentPopoverLayout.cardWidth(
            headerWidth: 500, rowWidths: [480], footerWidth: 150, boundsWidth: 360
        )
        XCTAssertEqual(windowCapped, 360 - HintIntentPopoverLayout.horizontalMargin)

        let tinyWindow = HintIntentPopoverLayout.cardWidth(
            headerWidth: 400, rowWidths: [350], footerWidth: 150, boundsWidth: 200
        )
        XCTAssertEqual(tinyWindow, 200)
    }

    func testMeasuredPopoverCardWidthExpandsForLongProviderContentAndHeader() {
        let target = CGRect(x: 40, y: 90, width: 120, height: 16)
        let shortPopover = HintOverlayView.IntentPopover(
            target: target,
            kindLabel: "URL",
            targetSummary: "example.com/pr/42",
            targetLabel: "a",
            items: [HintIntent(
                key: "y",
                title: "Copy URL",
                subtitle: "clipboard",
                action: .copyURL("https://example.com/pr/42")
            )]
        )
        XCTAssertEqual(
            HintOverlayView.popoverCardWidth(for: shortPopover, in: 900),
            HintIntentPopoverLayout.minCardWidth
        )

        let longRowPopover = HintOverlayView.IntentPopover(
            target: target,
            kindLabel: "UUID",
            targetSummary: "123e4567",
            targetLabel: "sa",
            items: [HintIntent(
                key: "o",
                title: "Open matching Pull Request details in browser",
                subtitle: "github.com/semanticart/keymonster",
                action: .copyURL("https://example.com")
            )]
        )
        let expandedRowWidth = HintOverlayView.popoverCardWidth(for: longRowPopover, in: 900)
        XCTAssertGreaterThan(expandedRowWidth, HintIntentPopoverLayout.minCardWidth)
        XCTAssertLessThanOrEqual(expandedRowWidth, HintIntentPopoverLayout.maxCardWidth)

        let longHeaderPopover = HintOverlayView.IntentPopover(
            target: target,
            kindLabel: "URL",
            targetSummary: String(repeating: "very-long-segment/", count: 12),
            targetLabel: "a",
            items: [HintIntent(
                key: "y",
                title: "Copy URL",
                subtitle: "clipboard",
                action: .copyURL("https://example.com")
            )]
        )
        XCTAssertEqual(
            HintOverlayView.popoverCardWidth(for: longHeaderPopover, in: 900),
            HintIntentPopoverLayout.maxCardWidth
        )
    }
}
