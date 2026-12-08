import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints")

/// Screenshots the screen region a zoomed hint view magnifies.
enum WindowCapture {
    /// Whether we've already raised the system Screen Recording prompt this
    /// launch. TCC shows it at most once, so later blocked attempts get our
    /// own alert offering the Settings pane instead.
    @MainActor private static var didPrompt = false

    /// Whether zoom can capture the screen right now. When it can't, raises
    /// the system Screen Recording prompt (first attempt this launch) or an
    /// alert offering the Settings pane, and returns false — callers should
    /// treat zoom as unavailable and dismiss rather than degrade.
    @MainActor
    static func ensureAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !didPrompt {
            didPrompt = true
            log.info("no Screen Recording permission; prompting")
            return CGRequestScreenCaptureAccess()
        }
        // Deferred: callers sit mid-keystroke handling, and runModal would
        // re-enter that.
        DispatchQueue.main.async { offerSettings() }
        return false
    }

    /// Captures `bounds` (global display coordinates, top-left origin — the
    /// same space AX frames are in) showing what's beneath `window`, so the
    /// overlay's own badges never appear in the shot. Gate with
    /// `ensureAccess()` first; without permission (or if capture fails) this
    /// returns nil. Asynchronous: ScreenCaptureKit has no blocking capture.
    @MainActor
    static func below(_ window: NSWindow?, bounds: CGRect) async -> ScreenGrab.Capture? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        guard let window, window.windowNumber > 0 else { return nil }
        return await ScreenGrab.capture(of: bounds, excluding: CGWindowID(window.windowNumber))
    }

    @MainActor
    private static func offerSettings() {
        let alert = NSAlert()
        alert.messageText = "Zoom needs Screen Recording permission"
        alert.informativeText = """
            Key Monster magnifies a screenshot of the area you zoom into. \
            The shot lives only in memory and is discarded when the zoom \
            closes — nothing is saved, and no audio or video is ever recorded. \
            Zoom stays unavailable until Screen Recording is granted and \
            Key Monster is relaunched.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let url = URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            NSWorkspace.shared.open(url)
        }
    }
}
