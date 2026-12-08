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
    func show(groups: [HintGrouping.Group], labels: [String], windowFrame: CGRect, banner: String?)
    func showBanner(_ text: String, windowFrame: CGRect)
    func showPanes(_ panes: [(rect: CGRect, label: String?)], windowFrame: CGRect, banner: String?)
    func update(typed: String)
    func apply(_ effect: LabelSession.Effect)
    func hide()
}

extension HintOverlayPresenting {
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
