import AppKit

/// Keystroke capture panel used by all interactive hint modes.
@MainActor
protocol HintKeyCapturing: AnyObject {
    var handler: ((HintKeyEvent) -> Void)? { get set }
    var classifier: HintKeyClassifier { get set }
    func start() -> Bool
    func stop()
}

/// Overlay presenter shared by `HintModeController`, `ScrollModeController`,
/// and `TextJumpController`.
@MainActor
protocol HintOverlayPresenting: AnyObject {
    func show(
        groups: [HintGrouping.Group],
        labels: [String],
        hasIntents: [Bool],
        windowFrame: CGRect,
        banner: String?
    )
    func showBanner(_ text: String, windowFrame: CGRect)
    func showPanes(_ panes: [(rect: CGRect, label: String?)], windowFrame: CGRect, banner: String?)
    func update(typed: String)
    func apply(_ effect: LabelSession.Effect)
    func zoomIn(area: CGRect, memberFrames: [CGRect], labels: [String], hasIntents: [Bool])
    func setShiftHeld(_ held: Bool)
    func showIntentPopover(
        target: CGRect,
        kindLabel: String,
        targetSummary: String,
        targetLabel: String,
        intents: [HintIntent]
    )
    func hideIntentPopover()
    func hide()
}

extension HintOverlayPresenting {
    func show(groups: [HintGrouping.Group], labels: [String], windowFrame: CGRect, banner: String?) {
        show(
            groups: groups,
            labels: labels,
            hasIntents: Array(repeating: false, count: groups.count),
            windowFrame: windowFrame,
            banner: banner
        )
    }

    func show(groups: [HintGrouping.Group], labels: [String], windowFrame: CGRect) {
        show(groups: groups, labels: labels, windowFrame: windowFrame, banner: nil)
    }

    func showPanes(_ panes: [(rect: CGRect, label: String?)], windowFrame: CGRect) {
        showPanes(panes, windowFrame: windowFrame, banner: nil)
    }
}

/// Overlay presenter for `GridModeController`.
@MainActor
protocol GridOverlayPresenting: AnyObject {
    func present(windowFrame: CGRect)
    func showHints(cells: [GridHints.Cell], typed: String)
    func showGrid(current: CGRect)
    func hide()
}

/// Continuous smooth scroller used by `ScrollModeController`.
@MainActor
protocol SmoothScrolling: AnyObject {
    func scroll(pixels: Int32, at point: CGPoint)
    func cancel()
}

extension HintKeyPanel: HintKeyCapturing {}
extension HintOverlay: HintOverlayPresenting {}
extension GridOverlay: GridOverlayPresenting {}
extension SmoothScroller: SmoothScrolling {}

extension HintModeController {
    @MainActor
    struct Dependencies {
        var overlay: any HintOverlayPresenting = HintOverlay()
        var keyInput: any HintKeyCapturing = HintKeyPanel()
        var isTrusted: @MainActor () -> Bool = { Paster.isTrusted }
        var requestAccess: @MainActor () -> Void = { Paster.requestAccess() }
        var ensureScreenAccess: @MainActor () -> Bool = { WindowCapture.ensureAccess() }
        var beep: @MainActor () -> Void = { NSSound.beep() }
        var frontmostApp: @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        }
        var scanAX: @MainActor () async -> AXHintTargetFinder.Scan? = {
            await AXHintTargetFinder.scanAsync()
        }
        var scanTerminal: @MainActor (NSRunningApplication?, Bool) async -> KittyLinkScanner.Outcome = {
            guard let app = $0 else { return KittyLinkScanner.Outcome() }
            return await KittyLinkScanner.scanAsync(app, findFiles: $1)
        }
        var click: @MainActor (CGPoint, MouseClicker.Button) -> Void = {
            MouseClicker.clickOnceOverlaySettles(at: $0, button: $1)
        }
        var typeBang: @MainActor (BangTarget, NSRunningApplication) -> Void = {
            KittyLinkScanner.type($0, in: $1)
        }
        var openFile: @MainActor (FileTarget, String, String?, NSRunningApplication?) -> Void = {
            KittyLinkScanner.open($0, script: $1, intent: $2, in: $3)
        }
        var openURL: @MainActor (String, Int?, NSRunningApplication) -> Void = {
            KittyLinkScanner.open($0, windowID: $1, in: $2)
        }
        var openExternalURL: @MainActor (String) -> Void = {
            if KittyLinkScanner.isChromeURL($0) {
                KittyLinkScanner.openInChrome($0)
            } else if let target = URL(string: $0) {
                NSWorkspace.shared.open(target)
            }
        }
        var runProviderScript: @MainActor (
            String, ProviderTarget, Character?, String?, NSRunningApplication?
        ) -> Void = {
            KittyLinkScanner.runProviderScript($0, match: $1, actionKey: $2, actionLabel: $3, in: $4)
        }
        var copyToClipboard: @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        var isShiftHeld: @MainActor () -> Bool = {
            NSEvent.modifierFlags.contains(.shift)
        }
        var filePathScript: @MainActor () -> String = {
            AppSettings.shared.filePathScript.trimmingCharacters(in: .whitespaces)
        }
        var screenBounds: @MainActor (CGRect) -> CGRect = { HintScreens.bounds(around: $0) }
        var noticeDuration: Duration = .seconds(6)
    }
}
