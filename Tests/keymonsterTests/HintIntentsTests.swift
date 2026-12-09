import AppKit
import CoreGraphics
import XCTest

@testable import keymonster

final class HintIntentsTests: XCTestCase {
    func testIntentsForURLFileBangAndPlainTargets() {
        let frame = CGRect(x: 10, y: 20, width: 100, height: 16)

        let urlTarget = HintTarget(frame: frame, linkURL: "https://example.com/pr/1")
        XCTAssertEqual(
            HintIntents.forTarget(urlTarget),
            [HintIntent(key: "y", title: "Copy URL", subtitle: "clipboard",
                        action: .copyURL("https://example.com/pr/1"))]
        )

        let file = FileTarget(path: "/Users/ship/src/app.swift", line: 42, column: 3)
        let fileTarget = HintTarget(frame: frame, file: file)
        XCTAssertEqual(
            HintIntents.forTarget(fileTarget),
            [
                HintIntent(key: "w", title: "New kitty window", subtitle: "same tmux",
                           action: .openFile(file, intent: "kitty-window")),
                HintIntent(key: "s", title: "New tmux session", subtitle: nil,
                           action: .openFile(file, intent: "tmux-session"))
            ]
        )

        let bangTarget = HintTarget(frame: frame, bang: BangTarget(command: "swift test", paneID: "%1"))
        XCTAssertEqual(HintIntents.forTarget(bangTarget), [])

        let plainTarget = HintTarget(frame: frame)
        XCTAssertEqual(HintIntents.forTarget(plainTarget), [])
    }

    func testHeaderFormatsFileAndURLSummaries() {
        let frame = CGRect(x: 0, y: 0, width: 80, height: 16)

        let fileWithLine = HintTarget(
            frame: frame,
            file: FileTarget(path: "/Users/ship/src/HintModeController.swift", line: 187, column: nil)
        )
        XCTAssertEqual(
            HintIntents.header(for: fileWithLine),
            HintIntents.Header(kindLabel: "FILE", summary: "HintModeController.swift:187")
        )

        let fileNoLine = HintTarget(
            frame: frame,
            file: FileTarget(path: "/Users/ship/src/Makefile", line: nil, column: nil)
        )
        XCTAssertEqual(
            HintIntents.header(for: fileNoLine),
            HintIntents.Header(kindLabel: "FILE", summary: "Makefile")
        )

        let httpsURL = HintTarget(frame: frame, linkURL: "https://github.com/semanticart/keymonster")
        XCTAssertEqual(
            HintIntents.header(for: httpsURL),
            HintIntents.Header(kindLabel: "URL", summary: "github.com/semanticart/keymonster")
        )

        let httpURL = HintTarget(frame: frame, linkURL: "http://localhost:8000/docs")
        XCTAssertEqual(
            HintIntents.header(for: httpURL),
            HintIntents.Header(kindLabel: "URL", summary: "localhost:8000/docs")
        )
    }

    func testPopoverLayoutPlacesBelowWhenRoomExists() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 100, y: 120, width: 200, height: 18)
        let cardSize = CGSize(width: 276, height: 120)

        let layout = HintIntentPopoverLayout.layout(target: target, cardSize: cardSize, bounds: bounds)
        XCTAssertEqual(layout.card, CGRect(x: 100, y: 146, width: 276, height: 120))
        XCTAssertEqual(layout.caretDirection, .upward)
        XCTAssertEqual(layout.caretX, 120)
    }

    func testPopoverLayoutFlipsAboveNearBottomEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 100, y: 550, width: 200, height: 18)
        let cardSize = CGSize(width: 276, height: 120)

        let layout = HintIntentPopoverLayout.layout(target: target, cardSize: cardSize, bounds: bounds)
        XCTAssertEqual(layout.card, CGRect(x: 100, y: 422, width: 276, height: 120))
        XCTAssertEqual(layout.caretDirection, .downward)
        XCTAssertEqual(layout.caretX, 120)
    }

    func testPopoverLayoutClampsHorizontallyAtRightAndLeftEdges() {
        let bounds = CGRect(x: 10, y: 0, width: 500, height: 400)
        let cardSize = CGSize(width: 276, height: 100)

        let rightTarget = CGRect(x: 420, y: 80, width: 60, height: 16)
        let right = HintIntentPopoverLayout.layout(
            target: rightTarget, cardSize: cardSize, bounds: bounds
        )
        XCTAssertEqual(right.card.maxX, 510)
        XCTAssertEqual(right.caretX, 440)

        let leftTarget = CGRect(x: 0, y: 80, width: 60, height: 16)
        let left = HintIntentPopoverLayout.layout(
            target: leftTarget, cardSize: cardSize, bounds: bounds
        )
        XCTAssertEqual(left.card.minX, 10)
        XCTAssertEqual(left.caretX, 22)
    }
}

@MainActor
final class HintIntentControllerTests: XCTestCase {
    private let windowFrame = CGRect(x: 0, y: 0, width: 800, height: 600)

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
    }

    func testHintModeControlOnURLOpensIntentPopoverAndCopiesURLOnY() async {
        let keyInput = IntentTestKeyCapture()
        let overlay = IntentTestOverlay()
        let urlFrame = CGRect(x: 100, y: 120, width: 220, height: 18)
        let axFrame = CGRect(x: 20, y: 20, width: 20, height: 20)
        var copied: [String] = []
        var openedURLs: [String] = []

        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { NSRunningApplication.current }
        deps.scanAX = {
            AXHintTargetFinder.Scan(
                targets: [
                    HintTarget(frame: axFrame),
                    HintTarget(frame: urlFrame, linkURL: "https://example.com/pr/42")
                ],
                windowFrame: self.windowFrame
            )
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.centerSmallHints = { false }
        deps.isControlHeld = { false }
        deps.copyToClipboard = { copied.append($0) }
        deps.openURL = { url, _ in openedURLs.append(url) }

        let controller = HintModeController(dependencies: deps)
        XCTAssertTrue(keyInput.classifier.acceptsControl)
        controller.toggle(button: .left)
        await waitUntil { !overlay.shownLabels.isEmpty }

        XCTAssertEqual(overlay.shownHasIntents, [false, true])
        keyInput.send(.controlChanged(true))
        XCTAssertEqual(overlay.controlHeldUpdates.last, true)

        let urlLabel = overlay.shownLabels[1]
        for (offset, char) in urlLabel.enumerated() {
            keyInput.send(.letter(char, shifted: false, control: offset == urlLabel.count - 1))
        }

        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(overlay.shownPopovers.count, 1)
        XCTAssertEqual(overlay.shownPopovers[0].kindLabel, "URL")
        XCTAssertEqual(overlay.shownPopovers[0].targetSummary, "example.com/pr/42")
        XCTAssertEqual(overlay.controlHeldUpdates.last, false)

        keyInput.send(.letter("y", shifted: false, control: true))
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(copied, ["https://example.com/pr/42"])
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testHintModeControlOnFileDispatchesKittyWindowAndTmuxSessionIntents() async {
        let keyInput = IntentTestKeyCapture()
        let overlay = IntentTestOverlay()
        let file = FileTarget(path: "/Users/ship/src/app.swift", line: 88, column: 4)
        var openedFiles: [OpenedFileCall] = []

        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { NSRunningApplication.current }
        deps.scanAX = {
            AXHintTargetFinder.Scan(
                targets: [HintTarget(frame: CGRect(x: 40, y: 90, width: 160, height: 16), file: file)],
                windowFrame: self.windowFrame
            )
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.centerSmallHints = { false }
        deps.isControlHeld = { false }
        deps.filePathScript = { "/Users/ship/bin/open-in-nvim" }
        deps.openFile = { file, script, intent, _ in
            openedFiles.append(OpenedFileCall(file: file, script: script, intent: intent))
        }

        let controller = HintModeController(dependencies: deps)
        let cases: [(key: Character, intent: String)] = [("w", "kitty-window"), ("s", "tmux-session")]
        for entry in cases {
            controller.toggle(button: .left)
            await waitUntil { !overlay.shownLabels.isEmpty }
            let label = overlay.shownLabels[0]
            keyInput.send(.letter(label.first!, shifted: false, control: true))
            keyInput.send(.letter(entry.key, shifted: false, control: false))
            XCTAssertFalse(controller.isActive)
            XCTAssertEqual(openedFiles.last?.file, file)
            XCTAssertEqual(openedFiles.last?.script, "/Users/ship/bin/open-in-nvim")
            XCTAssertEqual(openedFiles.last?.intent, entry.intent)
        }
    }

    func testHintModeIntentPopoverRejectsUnknownAndUnwindsOnBackspace() async {
        let keyInput = IntentTestKeyCapture()
        let overlay = IntentTestOverlay()
        let file = FileTarget(path: "/Users/ship/src/Makefile", line: 10, column: nil)
        var beeps = 0
        var controlHeld = false
        var openedFiles: [String?] = []

        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = { beeps += 1 }
        deps.frontmostApp = { NSRunningApplication.current }
        deps.scanAX = {
            AXHintTargetFinder.Scan(
                targets: [
                    HintTarget(frame: CGRect(x: 40, y: 90, width: 100, height: 16), file: file),
                    HintTarget(frame: CGRect(x: 40, y: 140, width: 60, height: 20))
                ],
                windowFrame: self.windowFrame
            )
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.centerSmallHints = { false }
        deps.isControlHeld = { controlHeld }
        deps.filePathScript = { "/Users/ship/bin/open-in-nvim" }
        deps.openFile = { _, _, intent, _ in openedFiles.append(intent) }

        let controller = HintModeController(dependencies: deps)
        controller.toggle(button: .left)
        await waitUntil { !overlay.shownLabels.isEmpty }

        keyInput.send(.letter(Character(overlay.shownLabels[1]), shifted: false, control: true))
        XCTAssertEqual(beeps, 1)
        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(overlay.shownPopovers.isEmpty)

        let fileLabel = Character(overlay.shownLabels[0])
        controlHeld = true
        keyInput.send(.letter(fileLabel, shifted: false, control: true))
        XCTAssertEqual(overlay.shownPopovers.count, 1)

        keyInput.send(.letter("z", shifted: false, control: false))
        XCTAssertEqual(beeps, 2)
        XCTAssertTrue(controller.isActive)

        keyInput.send(.backspace)
        XCTAssertEqual(overlay.hidePopoverCount, 1)
        XCTAssertEqual(overlay.controlHeldUpdates.last, true)
        XCTAssertTrue(controller.isActive)

        keyInput.send(.letter(fileLabel, shifted: false, control: false))
        XCTAssertEqual(openedFiles, [nil])
        XCTAssertFalse(controller.isActive)
    }

    func testHintModeIntentPopoverDismissesOnEscape() async {
        let keyInput = IntentTestKeyCapture()
        let overlay = IntentTestOverlay()
        let file = FileTarget(path: "/Users/ship/src/Makefile", line: 10, column: nil)

        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { NSRunningApplication.current }
        deps.scanAX = {
            AXHintTargetFinder.Scan(
                targets: [HintTarget(frame: CGRect(x: 40, y: 90, width: 100, height: 16), file: file)],
                windowFrame: self.windowFrame
            )
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.centerSmallHints = { false }
        deps.isControlHeld = { false }

        let controller = HintModeController(dependencies: deps)
        controller.toggle(button: .left)
        await waitUntil { !overlay.shownLabels.isEmpty }
        keyInput.send(.letter(Character(overlay.shownLabels[0]), shifted: false, control: true))
        XCTAssertEqual(overlay.shownPopovers.count, 1)
        keyInput.send(.escape)
        XCTAssertFalse(controller.isActive)
    }
}

@MainActor
private struct OpenedFileCall {
    let file: FileTarget
    let script: String
    let intent: String?
}

@MainActor
private final class IntentTestKeyCapture: HintKeyCapturing {
    var handler: ((HintKeyEvent) -> Void)?
    var classifier = HintKeyClassifier()
    func start() -> Bool { true }
    func stop() {}
    func send(_ event: HintKeyEvent) { handler?(event) }
}

@MainActor
private final class IntentTestOverlay: HintOverlayPresenting {
    struct ShownPopover: Equatable {
        let target: CGRect
        let kindLabel: String
        let targetSummary: String
        let targetLabel: String
        let intents: [HintIntent]
    }

    private(set) var shownLabels: [String] = []
    private(set) var shownHasIntents: [Bool] = []
    private(set) var controlHeldUpdates: [Bool] = []
    private(set) var shownPopovers: [ShownPopover] = []
    private(set) var hidePopoverCount = 0

    func show(
        groups: [HintGrouping.Group],
        labels: [String],
        hasIntents: [Bool],
        windowFrame: CGRect,
        banner: String?
    ) {
        shownLabels = labels
        shownHasIntents = hasIntents
    }

    func showBanner(_ text: String, windowFrame: CGRect) {}
    func showPanes(_ panes: [(rect: CGRect, label: String?)], windowFrame: CGRect, banner: String?) {}
    func update(typed: String) {}
    func apply(_ effect: LabelSession.Effect) {}
    func zoomIn(area: CGRect, memberFrames: [CGRect], labels: [String], hasIntents: [Bool]) {}
    func setControlHeld(_ held: Bool) { controlHeldUpdates.append(held) }

    func showIntentPopover(
        target: CGRect,
        kindLabel: String,
        targetSummary: String,
        targetLabel: String,
        intents: [HintIntent]
    ) {
        shownPopovers.append(ShownPopover(
            target: target, kindLabel: kindLabel, targetSummary: targetSummary,
            targetLabel: targetLabel, intents: intents
        ))
    }

    func hideIntentPopover() { hidePopoverCount += 1 }
    func hide() {
        shownLabels = []
        shownHasIntents = []
    }
}
