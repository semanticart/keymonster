import AppKit
import SwiftUI

/// Minimal window surface that `SettingsWindowController` drives, so lifecycle
/// tests can exercise reuse and close cleanup without instantiating SwiftUI or
/// AppKit windows.
@MainActor
protocol SettingsWindowing: AnyObject {
    var isMiniaturized: Bool { get }
    func deminiaturize(_ sender: Any?)
    func makeKeyAndOrderFront(_ sender: Any?)
}

extension NSWindow: SettingsWindowing {}

/// Owns the single Settings window: creates it on demand, brings an existing
/// (or miniaturized) instance back to front instead of opening duplicates, and
/// clears observers and any active shortcut recording when it closes.
@MainActor
final class SettingsWindowController {
    struct CreatedWindow {
        let window: any SettingsWindowing
        let sizeObservation: NSKeyValueObservation?
        let observedObject: AnyObject
    }

    @MainActor
    struct Dependencies {
        var notificationCenter: NotificationCenter = .default
        var activateApp: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }
        var cancelRecording: @MainActor () -> Void = { AppSettings.shared.cancelRecording() }
        var makeWindow: @MainActor () -> CreatedWindow = { SettingsWindowController.buildDefaultWindow() }
    }

    private let deps: Dependencies
    private var window: (any SettingsWindowing)?
    private var sizeObservation: NSKeyValueObservation?
    private var fitObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?

    init(dependencies: Dependencies = Dependencies()) {
        self.deps = dependencies
    }

    func show() {
        // As an accessory app we're not activated by a status-item click, so
        // an already-open window covered by another app needs activation first.
        if let window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            deps.activateApp()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let created = deps.makeWindow()
        observeWindow(created)
        window = created.window
        deps.activateApp()
        created.window.makeKeyAndOrderFront(nil)
    }

    private func observeWindow(_ created: CreatedWindow) {
        clearObservers()
        sizeObservation = created.sizeObservation
        if let nsWindow = created.window as? NSWindow {
            fitObserver = deps.notificationCenter.addObserver(
                forName: NSWindow.didResizeNotification, object: nsWindow, queue: .main
            ) { [weak nsWindow] _ in
                MainActor.assumeIsolated { nsWindow?.slideOntoScreen() }
            }
        }
        closeObserver = deps.notificationCenter.addObserver(
            forName: NSWindow.willCloseNotification, object: created.observedObject, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWindowWillClose()
            }
        }
    }

    private func handleWindowWillClose() {
        deps.cancelRecording()
        clearObservers()
        window = nil
    }

    private func clearObservers() {
        sizeObservation = nil
        if let observer = fitObserver {
            deps.notificationCenter.removeObserver(observer)
            fitObserver = nil
        }
        if let observer = closeObserver {
            deps.notificationCenter.removeObserver(observer)
            closeObserver = nil
        }
    }

    private static func buildDefaultWindow() -> CreatedWindow {
        let hosting = NSHostingController(rootView: SettingsView())
        // Track the SwiftUI content's ideal size in preferredContentSize so the
        // window can auto-size to whichever tab is selected.
        hosting.sizingOptions = .preferredContentSize
        hosting.view.layoutSubtreeIfNeeded()

        let win = NSWindow(contentViewController: hosting)
        win.title = "Key Monster Settings"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.setContentSize(hosting.view.fittingSize)
        win.center()

        let sizeObservation = hosting.observe(\.preferredContentSize, options: [.new]) { [weak win] _, change in
            guard let size = change.newValue, size != .zero else { return }
            MainActor.assumeIsolated { win?.resizeContentKeepingTopLeft(to: size) }
        }
        return CreatedWindow(window: win, sizeObservation: sizeObservation, observedObject: win)
    }
}

private extension NSWindow {
    /// Moves the window up just enough that its bottom edge is on screen.
    func slideOntoScreen() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let newY = WindowFit.originY(forHeight: frame.height, proposed: frame.minY, in: visible)
        if newY != frame.minY { setFrameOrigin(NSPoint(x: frame.minX, y: newY)) }
    }

    /// Resize to a new content size, keeping the top-left corner where it is —
    /// how Settings-style windows grow and shrink when tabs change. A plain
    /// setContentSize pins the bottom-left instead, so the title bar would jump.
    func resizeContentKeepingTopLeft(to contentSize: NSSize) {
        var frame = frame
        let topLeft = NSPoint(x: frame.minX, y: frame.maxY)
        frame.size = frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        frame.origin = NSPoint(x: topLeft.x, y: topLeft.y - frame.height)
        guard frame != self.frame else { return }
        setFrame(frame, display: true, animate: true)
    }
}

enum WindowFit {
    /// The window's bottom edge (AppKit y) once it's pulled back onto
    /// `visible`: a tab switch that grows the window downward slides it up
    /// just enough to keep its bottom on screen, never past the top.
    static func originY(forHeight height: CGFloat, proposed: CGFloat, in visible: CGRect) -> CGFloat {
        min(max(proposed, visible.minY), max(visible.maxY - height, visible.minY))
    }
}
