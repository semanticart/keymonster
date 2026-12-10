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
                action: .copyText("https://example.com/pr/42")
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
                action: .copyText("https://example.com")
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
                action: .copyText("https://example.com")
            )]
        )
        XCTAssertEqual(
            HintOverlayView.popoverCardWidth(for: longHeaderPopover, in: 900),
            HintIntentPopoverLayout.maxCardWidth
        )
    }

    func testFileIntentsOfferAllUniqueCopyOptionsAndOmitDuplicates() {
        let frame = CGRect(x: 10, y: 20, width: 100, height: 16)

        // Relative path with line & column: y (abs), l (abs:line:col), p (printed), w, s.
        let relWithLine = FileTarget(
            path: "/Users/ship/src/app.swift", line: 42, column: 3, printed: "src/app.swift:42:3"
        )
        XCTAssertEqual(
            HintIntents.forTarget(HintTarget(frame: frame, file: relWithLine)),
            [
                HintIntent(key: "y", title: "Copy path", subtitle: "clipboard",
                           action: .copyText("/Users/ship/src/app.swift")),
                HintIntent(key: "l", title: "Copy path with line", subtitle: ":42:3",
                           action: .copyText("/Users/ship/src/app.swift:42:3")),
                HintIntent(key: "p", title: "Copy as printed", subtitle: "src/app.swift:42:3",
                           action: .copyText("src/app.swift:42:3")),
                HintIntent(key: "w", title: "New kitty window", subtitle: "same tmux",
                           action: .openFile(relWithLine, intent: "kitty-window")),
                HintIntent(key: "s", title: "New tmux session", subtitle: nil,
                           action: .openFile(relWithLine, intent: "tmux-session"))
            ]
        )

        // Absolute path without line: printed matches path, so only y, w, s.
        let absNoLine = FileTarget(
            path: "/etc/hosts", line: nil, column: nil, printed: "/etc/hosts"
        )
        XCTAssertEqual(
            HintIntents.forTarget(HintTarget(frame: frame, file: absNoLine)).map(\.key),
            ["y", "w", "s"]
        )

        // Absolute path with line: printed matches pathWithLocation, so p is omitted.
        let absWithLine = FileTarget(
            path: "/Users/ship/src/a.swift", line: 10, column: nil, printed: "/Users/ship/src/a.swift:10"
        )
        XCTAssertEqual(
            HintIntents.forTarget(HintTarget(frame: frame, file: absWithLine)).map(\.key),
            ["y", "l", "w", "s"]
        )

        // Relative path without line: l is omitted, p is shown.
        let relNoLine = FileTarget(
            path: "/Users/ship/src/Makefile", line: nil, column: nil, printed: "Makefile"
        )
        XCTAssertEqual(
            HintIntents.forTarget(HintTarget(frame: frame, file: relNoLine)).map(\.key),
            ["y", "p", "w", "s"]
        )
    }
}
