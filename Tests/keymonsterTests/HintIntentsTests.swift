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
                        action: .copyText("https://example.com/pr/1"))]
        )

        let file = FileTarget(path: "/Users/ship/src/app.swift", line: 42, column: 3)
        let fileTarget = HintTarget(frame: frame, file: file)
        XCTAssertEqual(
            HintIntents.forTarget(fileTarget),
            [
                HintIntent(key: "y", title: "Copy path", subtitle: "clipboard",
                           action: .copyText("/Users/ship/src/app.swift")),
                HintIntent(key: "l", title: "Copy path with line", subtitle: ":42:3",
                           action: .copyText("/Users/ship/src/app.swift:42:3")),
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

        let chromeURL = HintTarget(frame: frame, linkURL: "chrome://extensions")
        XCTAssertEqual(
            HintIntents.header(for: chromeURL),
            HintIntents.Header(kindLabel: "URL", summary: "chrome://extensions")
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

    private struct TestHarness {
        let controller: HintModeController
        let keyInput: IntentTestKeyCapture
        let overlay: IntentTestOverlay
    }

    private func makeController(
        targets: [HintTarget],
        isShiftHeld: @escaping @MainActor () -> Bool = { false },
        onCopy: @escaping @MainActor (String) -> Void = { _ in },
        onURL: @escaping @MainActor (String) -> Void = { _ in },
        onFile: @escaping @MainActor (FileTarget, String, String?) -> Void = { _, _, _ in },
        onClick: @escaping @MainActor (MouseClicker.Button) -> Void = { _ in },
        onBeep: @escaping @MainActor () -> Void = {}
    ) -> TestHarness {
        let keyInput = IntentTestKeyCapture()
        let overlay = IntentTestOverlay()
        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = onBeep
        deps.frontmostApp = { NSRunningApplication.current }
        deps.scanAX = { AXHintTargetFinder.Scan(targets: targets, windowFrame: self.windowFrame) }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.isShiftHeld = isShiftHeld
        deps.filePathScript = { "/Users/ship/.bin/open-in-nvim" }
        deps.copyToClipboard = onCopy
        deps.openURL = { url, _, _ in onURL(url) }
        deps.openFile = { file, script, intent, _ in onFile(file, script, intent) }
        deps.click = { _, button in onClick(button) }
        return TestHarness(
            controller: HintModeController(dependencies: deps), keyInput: keyInput, overlay: overlay
        )
    }

    func testHintModeShiftOnURLOpensIntentPopoverAndCopiesURLOnY() async {
        let urlFrame = CGRect(x: 100, y: 120, width: 220, height: 18)
        let axFrame = CGRect(x: 20, y: 20, width: 20, height: 20)
        var copied: [String] = []
        var openedURLs: [String] = []
        let harness = makeController(
            targets: [
                HintTarget(frame: axFrame),
                HintTarget(frame: urlFrame, linkURL: "https://example.com/pr/42")
            ],
            onCopy: { copied.append($0) },
            onURL: { openedURLs.append($0) }
        )
        XCTAssertTrue(harness.keyInput.classifier.reportsShiftChanges)
        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }

        XCTAssertEqual(harness.overlay.shownHasIntents, [false, true])
        harness.keyInput.send(.shiftChanged(true))
        XCTAssertEqual(harness.overlay.shiftHeldUpdates.last, true)

        let urlLabel = harness.overlay.shownLabels[1]
        for (offset, char) in urlLabel.enumerated() {
            harness.keyInput.send(.letter(char, shifted: offset == urlLabel.count - 1))
        }
        XCTAssertTrue(harness.controller.isActive)
        XCTAssertEqual(harness.overlay.shownPopovers.count, 1)
        XCTAssertEqual(harness.overlay.shownPopovers[0].kindLabel, "URL")
        XCTAssertEqual(harness.overlay.shownPopovers[0].targetSummary, "example.com/pr/42")
        XCTAssertEqual(harness.overlay.shiftHeldUpdates.last, false)

        harness.keyInput.send(.letter("y", shifted: true))
        XCTAssertFalse(harness.controller.isActive)
        XCTAssertEqual(copied, ["https://example.com/pr/42"])
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testHintModeShiftOnFileDispatchesKittyWindowAndTmuxSessionIntents() async {
        let file = FileTarget(path: "/Users/ship/src/app.swift", line: 88, column: 4)
        var openedFiles: [OpenedFileCall] = []
        let harness = makeController(
            targets: [HintTarget(frame: CGRect(x: 40, y: 90, width: 160, height: 16), file: file)],
            onFile: { openedFiles.append(OpenedFileCall(file: $0, script: $1, intent: $2)) }
        )

        let cases: [(key: Character, intent: String)] = [("w", "kitty-window"), ("s", "tmux-session")]
        for entry in cases {
            harness.controller.toggle(button: .left)
            await waitUntil { !harness.overlay.shownLabels.isEmpty }
            let label = harness.overlay.shownLabels[0]
            harness.keyInput.send(.letter(label.first!, shifted: true))
            harness.keyInput.send(.letter(entry.key, shifted: false))
            XCTAssertFalse(harness.controller.isActive)
            XCTAssertEqual(openedFiles.last?.file, file)
            XCTAssertEqual(openedFiles.last?.script, "/Users/ship/.bin/open-in-nvim")
            XCTAssertEqual(openedFiles.last?.intent, entry.intent)
        }
    }

    func testHintModePopoverUnwindsOnBackspaceAndRejectsUnknown() async {
        let file = FileTarget(path: "/Users/ship/src/Makefile", line: 10, column: nil)
        var beeps = 0
        var shiftHeld = false
        var openedFiles: [String?] = []
        let harness = makeController(
            targets: [HintTarget(frame: CGRect(x: 40, y: 90, width: 100, height: 16), file: file)],
            isShiftHeld: { shiftHeld },
            onFile: { _, _, intent in openedFiles.append(intent) },
            onBeep: { beeps += 1 }
        )

        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }
        let fileLabel = Character(harness.overlay.shownLabels[0])
        shiftHeld = true
        harness.keyInput.send(.letter(fileLabel, shifted: true))
        XCTAssertEqual(harness.overlay.shownPopovers.count, 1)

        harness.keyInput.send(.letter("z", shifted: false))
        XCTAssertEqual(beeps, 1)
        XCTAssertTrue(harness.controller.isActive)

        harness.keyInput.send(.backspace)
        XCTAssertEqual(harness.overlay.hidePopoverCount, 1)
        XCTAssertEqual(harness.overlay.shiftHeldUpdates.last, true)
        XCTAssertTrue(harness.controller.isActive)

        harness.keyInput.send(.letter(fileLabel, shifted: false))
        XCTAssertEqual(openedFiles, [nil])
        XCTAssertFalse(harness.controller.isActive)
    }

    func testHintModeShiftOnPlainTargetStillClicksOppositeButton() async {
        var clicks: [MouseClicker.Button] = []
        let harness = makeController(
            targets: [HintTarget(frame: CGRect(x: 40, y: 140, width: 60, height: 20))],
            onClick: { clicks.append($0) }
        )
        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }
        harness.keyInput.send(.letter(Character(harness.overlay.shownLabels[0]), shifted: true))
        XCTAssertFalse(harness.controller.isActive)
        XCTAssertEqual(clicks, [.right])
        XCTAssertTrue(harness.overlay.shownPopovers.isEmpty)
    }

    func testHintModeIntentPopoverDismissesOnEscape() async {
        let file = FileTarget(path: "/Users/ship/src/Makefile", line: 10, column: nil)
        let harness = makeController(
            targets: [HintTarget(frame: CGRect(x: 40, y: 90, width: 100, height: 16), file: file)]
        )
        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }
        harness.keyInput.send(.letter(Character(harness.overlay.shownLabels[0]), shifted: true))
        XCTAssertEqual(harness.overlay.shownPopovers.count, 1)
        harness.keyInput.send(.escape)
        XCTAssertFalse(harness.controller.isActive)
    }

    func testHintModeShiftOnFileCopiesPathLocationOrPrintedText() async {
        let file = FileTarget(
            path: "/Users/ship/src/app.swift", line: 88, column: 4, printed: "src/app.swift:88:4"
        )
        var copied: [String] = []
        var openedFiles = 0
        let harness = makeController(
            targets: [HintTarget(frame: CGRect(x: 40, y: 90, width: 160, height: 16), file: file)],
            onCopy: { copied.append($0) },
            onFile: { _, _, _ in openedFiles += 1 }
        )

        let cases: [(key: Character, expected: String)] = [
            ("y", "/Users/ship/src/app.swift"),
            ("l", "/Users/ship/src/app.swift:88:4"),
            ("p", "src/app.swift:88:4")
        ]
        for entry in cases {
            harness.controller.toggle(button: .left)
            await waitUntil { !harness.overlay.shownLabels.isEmpty }
            let label = harness.overlay.shownLabels[0]
            harness.keyInput.send(.letter(label.first!, shifted: true))
            harness.keyInput.send(.letter(entry.key, shifted: false))
            XCTAssertFalse(harness.controller.isActive)
            XCTAssertEqual(copied.last, entry.expected)
        }
        XCTAssertEqual(openedFiles, 0)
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
    private(set) var shiftHeldUpdates: [Bool] = []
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
    func setShiftHeld(_ held: Bool) { shiftHeldUpdates.append(held) }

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
