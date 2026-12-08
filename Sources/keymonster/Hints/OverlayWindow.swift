import AppKit

/// Shared factory for transparent, click-through `.screenSaver`-level overlay windows
/// used by `HintOverlay` and `GridOverlay`.
@MainActor
enum OverlayWindow {
    static func make(axFrame: CGRect) -> (window: NSWindow, cocoaFrame: CGRect)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let cocoaFrame = HintGeometry.cocoaRect(
            fromAX: axFrame, primaryScreenHeight: primary.frame.height
        )
        let window = NSWindow(
            contentRect: cocoaFrame, styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.isReleasedWhenClosed = false
        return (window, cocoaFrame)
    }
}
