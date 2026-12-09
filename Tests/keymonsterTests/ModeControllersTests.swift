import AppKit
import ApplicationServices
import XCTest
@testable import keymonster

@MainActor
private final class FakeKeyCapture: HintKeyCapturing {
    var handler: ((HintKeyEvent) -> Void)?
    var classifier = HintKeyClassifier()
    var startResult = true
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() -> Bool {
        startCount += 1
        return startResult
    }

    func stop() {
        stopCount += 1
    }

    func send(_ event: HintKeyEvent) {
        handler?(event)
    }
}

@MainActor
private final class FakeHintOverlay: HintOverlayPresenting {
    struct ShownPopover: Equatable {
        let target: CGRect
        let kindLabel: String
        let targetSummary: String
        let targetLabel: String
        let intents: [HintIntent]
    }

    private(set) var shownLabels: [String] = []
    private(set) var shownHasIntents: [Bool] = []
    private(set) var shownPanes: [[(rect: CGRect, label: String?)]] = []
    private(set) var banners: [String] = []
    private(set) var typedUpdates: [String] = []
    private(set) var effects: [LabelSession.Effect] = []
    private(set) var controlHeldUpdates: [Bool] = []
    private(set) var shownPopovers: [ShownPopover] = []
    private(set) var hidePopoverCount = 0
    private(set) var hideCount = 0

    func show(
        groups: [HintGrouping.Group],
        labels: [String],
        hasIntents: [Bool],
        windowFrame: CGRect,
        banner: String?
    ) {
        shownLabels = labels
        shownHasIntents = hasIntents
        if let banner { banners.append(banner) }
    }

    func showBanner(_ text: String, windowFrame: CGRect) {
        banners.append(text)
    }

    func showPanes(_ panes: [(rect: CGRect, label: String?)], windowFrame: CGRect, banner: String?) {
        shownPanes.append(panes)
        if let banner { banners.append(banner) }
    }

    func update(typed: String) {
        typedUpdates.append(typed)
    }

    func apply(_ effect: LabelSession.Effect) {
        effects.append(effect)
    }

    func zoomIn(area: CGRect, memberFrames: [CGRect], labels: [String], hasIntents: [Bool]) {
        effects.append(.zoomIn(area: area, memberFrames: memberFrames, labels: labels))
    }

    func setControlHeld(_ held: Bool) {
        controlHeldUpdates.append(held)
    }

    func showIntentPopover(
        target: CGRect,
        kindLabel: String,
        targetSummary: String,
        targetLabel: String,
        intents: [HintIntent]
    ) {
        shownPopovers.append(ShownPopover(
            target: target,
            kindLabel: kindLabel,
            targetSummary: targetSummary,
            targetLabel: targetLabel,
            intents: intents
        ))
    }

    func hideIntentPopover() {
        hidePopoverCount += 1
    }

    func hide() {
        hideCount += 1
    }
}

@MainActor
private final class FakeGridOverlay: GridOverlayPresenting {
    private(set) var presentedFrames: [CGRect] = []
    private(set) var lastHintCells: [GridHints.Cell] = []
    private(set) var lastTyped = ""
    private(set) var shownGridFrames: [CGRect] = []
    private(set) var hideCount = 0

    func present(windowFrame: CGRect) {
        presentedFrames.append(windowFrame)
    }

    func showHints(cells: [GridHints.Cell], typed: String) {
        lastHintCells = cells
        lastTyped = typed
    }

    func showGrid(current: CGRect) {
        shownGridFrames.append(current)
    }

    func hide() {
        hideCount += 1
    }
}

@MainActor
private final class FakeScroller: SmoothScrolling {
    private(set) var scrollCalls: [(pixels: Int32, point: CGPoint)] = []
    private(set) var cancelCount = 0

    func scroll(pixels: Int32, at point: CGPoint) {
        scrollCalls.append((pixels, point))
    }

    func cancel() {
        cancelCount += 1
    }
}

@MainActor
final class ModeControllersTests: XCTestCase {
    private let windowFrame = CGRect(x: 0, y: 0, width: 800, height: 600)

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
    }

    func testHintModeActivatesAndCommitsClickWithOppositeButtonOnShift() async {
        let keyInput = FakeKeyCapture()
        let overlay = FakeHintOverlay()
        let targetFrame = CGRect(x: 100, y: 120, width: 80, height: 24)
        var clicks: [(point: CGPoint, button: MouseClicker.Button)] = []

        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { nil }
        deps.scanAX = {
            AXHintTargetFinder.Scan(targets: [HintTarget(frame: targetFrame)], windowFrame: self.windowFrame)
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.centerSmallHints = { false }
        deps.click = { clicks.append(($0, $1)) }

        let controller = HintModeController(dependencies: deps)
        controller.toggle(button: .left)
        await waitUntil { !overlay.shownLabels.isEmpty }

        XCTAssertTrue(controller.isActive)
        let label = overlay.shownLabels[0]
        for (offset, char) in label.enumerated() {
            keyInput.send(.letter(char, shifted: offset == label.count - 1))
        }

        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(clicks.count, 1)
        XCTAssertEqual(clicks[0].point, CGPoint(x: targetFrame.midX, y: targetFrame.midY))
        XCTAssertEqual(clicks[0].button, .right)
    }

    func testHintModeSameButtonDismissesAndStaleScanDropsWhenFrontmostChanges() async {
        let keyInput = FakeKeyCapture()
        let overlay = FakeHintOverlay()
        var currentApp: NSRunningApplication? = NSRunningApplication.current

        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { currentApp }
        deps.scanAX = {
            currentApp = nil
            return AXHintTargetFinder.Scan(
                targets: [HintTarget(frame: CGRect(x: 20, y: 20, width: 40, height: 20))],
                windowFrame: self.windowFrame
            )
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }

        let staleController = HintModeController(dependencies: deps)
        staleController.toggle(button: .left)
        await waitUntil { !staleController.isActive }
        XCTAssertEqual(keyInput.startCount, 0)

        deps.frontmostApp = { nil }
        let activeController = HintModeController(dependencies: deps)
        activeController.toggle(button: .left)
        await waitUntil { !overlay.shownLabels.isEmpty }
        XCTAssertTrue(activeController.isActive)

        activeController.toggle(button: .left)
        XCTAssertFalse(activeController.isActive)
        XCTAssertEqual(keyInput.stopCount, 1)
    }

    func testGridModeZoomsOnHintAndEnterClicksRegionCenter() {
        let keyInput = FakeKeyCapture()
        let overlay = FakeGridOverlay()
        var clicks: [(point: CGPoint, button: MouseClicker.Button)] = []

        var deps = GridModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.ensureScreenAccess = { true }
        deps.focusedWindowFrame = { self.windowFrame }
        deps.click = { clicks.append(($0, $1)) }

        let controller = GridModeController(dependencies: deps)
        controller.toggle()
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(overlay.presentedFrames, [windowFrame])
        XCTAssertFalse(overlay.lastHintCells.isEmpty)

        let picked = overlay.lastHintCells[0]
        for char in picked.label {
            keyInput.send(.letter(char, shifted: false))
        }
        XCTAssertEqual(overlay.shownGridFrames, [picked.rect])

        keyInput.send(.enter(shifted: true))
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(clicks.count, 1)
        XCTAssertEqual(clicks[0].point, CGPoint(x: picked.rect.midX, y: picked.rect.midY))
        XCTAssertEqual(clicks[0].button, .right)
    }

    func testGridModeDismissesWhenScreenAccessIsMissing() {
        let keyInput = FakeKeyCapture()
        let overlay = FakeGridOverlay()

        var deps = GridModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.ensureScreenAccess = { false }
        deps.focusedWindowFrame = { self.windowFrame }

        let controller = GridModeController(dependencies: deps)
        controller.toggle()
        let picked = overlay.lastHintCells[0]
        for char in picked.label {
            keyInput.send(.letter(char, shifted: false))
        }

        XCTAssertFalse(controller.isActive)
        XCTAssertTrue(overlay.shownGridFrames.isEmpty)
        XCTAssertEqual(overlay.hideCount, 1)
    }

    func testScrollModeSplitsKittyTmuxPanesSelectsAndScrolls() async {
        let keyInput = FakeKeyCapture()
        let overlay = FakeHintOverlay()
        let scroller = FakeScroller()
        let paneA = CGRect(x: 0, y: 0, width: 400, height: 600)
        let paneB = CGRect(x: 400, y: 0, width: 400, height: 600)
        var remembered: [String] = []

        let paneElement = AXUIElementCreateApplication(getpid())

        var deps = ScrollModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.scroller = scroller
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { NSRunningApplication.current }
        deps.isKitty = { _ in true }
        deps.scanAX = {
            AXScrollPaneFinder.Scan(
                panes: [ScrollPane(element: paneElement, frame: self.windowFrame, tracksElement: true)],
                windowFrame: self.windowFrame,
                pageURL: URL(string: "https://docs.example.com/guide")
            )
        }
        deps.tmuxFrames = { _, _ in [paneA, paneB] }
        deps.currentPaneFrame = { $0.frame }
        deps.scrollPixels = { letter, shifted in
            letter == "j" ? (shifted ? -240 : -80) : nil
        }
        deps.largestScrollDomains = { remembered }
        deps.addLargestScrollDomain = { remembered.append($0) }

        let controller = ScrollModeController(dependencies: deps)
        controller.toggle()
        await waitUntil { !overlay.shownPanes.isEmpty }

        let label = overlay.shownPanes[0][1].label!
        for char in label {
            keyInput.send(.letter(char, shifted: false))
        }
        keyInput.send(.letter("j", shifted: false))
        XCTAssertEqual(scroller.scrollCalls.count, 1)
        XCTAssertEqual(scroller.scrollCalls[0].pixels, -80)
        XCTAssertEqual(scroller.scrollCalls[0].point, CGPoint(x: paneB.midX, y: paneB.midY))

        keyInput.send(.letter("!", shifted: false))
        XCTAssertEqual(remembered, ["docs.example.com"])

        keyInput.send(.escape)
        XCTAssertFalse(controller.isActive)
        XCTAssertGreaterThanOrEqual(scroller.cancelCount, 2)
    }

    func testTextJumpJumpsImmediatelyOnSingleMatchAndUnwindsOnBackspace() {
        let keyInput = FakeKeyCapture()
        let overlay = FakeHintOverlay()
        let element = AXUIElementCreateApplication(getpid())
        var cursorPlacements: [TextCaret] = []
        var matches: [TextOccurrence] = []

        var deps = TextJumpController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.focusedText = { AXFocusedText.Focus(element: element, value: "aba") }
        deps.focusedWindowFrame = { self.windowFrame }
        deps.occurrences = { _, _, _, _ in matches }
        deps.setCursor = { _, caret in cursorPlacements.append(caret) }
        deps.screenBounds = { $0 }

        matches = [TextOccurrence(rect: CGRect(x: 30, y: 40, width: 10, height: 14), caret: .offset(1))]
        let jumpController = TextJumpController(dependencies: deps)
        jumpController.toggle()
        XCTAssertTrue(jumpController.isActive)
        keyInput.send(.letter("b", shifted: false))
        XCTAssertFalse(jumpController.isActive)
        XCTAssertEqual(cursorPlacements, [.offset(1)])

        matches = [
            TextOccurrence(rect: CGRect(x: 10, y: 40, width: 10, height: 14), caret: .offset(0)),
            TextOccurrence(rect: CGRect(x: 50, y: 40, width: 10, height: 14), caret: .offset(2))
        ]
        jumpController.toggle()
        keyInput.send(.letter("a", shifted: false))
        XCTAssertEqual(overlay.shownLabels.count, 2)
        keyInput.send(.backspace)
        XCTAssertTrue(jumpController.isActive)
        XCTAssertEqual(overlay.banners.last, "Jump to a character…")
        keyInput.send(.escape)
        XCTAssertFalse(jumpController.isActive)
    }
}
