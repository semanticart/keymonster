import AppKit
import SwiftUI

/// A panel-level action bound to a key while a floating finder/history panel
/// is visible. Pure so the key bindings are testable without an `NSPanel`.
enum FinderCommand: Equatable {
    case dismiss
    /// Move the highlight by this many rows (positive = down / older).
    case moveSelection(Int)
    /// Scroll the detail pane by this many steps (positive = down).
    case scrollDetail(Int)
    /// Activate the highlighted item.
    case activate

    private static let relevantModifiers: NSEvent.ModifierFlags = [
        .command, .option, .shift, .control
    ]

    static func from(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil,
        supportsDetailScroll: Bool = false
    ) -> FinderCommand? {
        let mods = modifiers.intersection(relevantModifiers)
        if mods == .control, let character = charactersIgnoringModifiers?.lowercased() {
            if let command = controlCommand(for: character, supportsDetailScroll: supportsDetailScroll) {
                return command
            }
        }
        return keyCodeCommand(
            keyCode: keyCode,
            modifiers: mods,
            allowControlKeyCodes: charactersIgnoringModifiers == nil,
            supportsDetailScroll: supportsDetailScroll
        )
    }

    private static func controlCommand(for character: String, supportsDetailScroll: Bool) -> FinderCommand? {
        switch character {
        case "n": return .moveSelection(1)
        case "p": return .moveSelection(-1)
        case "j" where supportsDetailScroll: return .scrollDetail(1)
        case "k" where supportsDetailScroll: return .scrollDetail(-1)
        default: return nil
        }
    }

    private static func keyCodeCommand(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        allowControlKeyCodes: Bool,
        supportsDetailScroll: Bool
    ) -> FinderCommand? {
        switch keyCode {
        case 53 where modifiers.isEmpty || modifiers == .control:
            return .dismiss
        case 125 where modifiers.isEmpty, 45 where allowControlKeyCodes && modifiers == .control:
            return .moveSelection(1)
        case 126 where modifiers.isEmpty, 35 where allowControlKeyCodes && modifiers == .control:
            return .moveSelection(-1)
        case 38 where supportsDetailScroll && allowControlKeyCodes && modifiers == .control:
            return .scrollDetail(1)
        case 40 where supportsDetailScroll && allowControlKeyCodes && modifiers == .control:
            return .scrollDetail(-1)
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty:
            return .activate
        default:
            return nil
        }
    }

    static func from(
        keyCode: UInt16,
        control: Bool,
        supportsDetailScroll: Bool = false
    ) -> FinderCommand? {
        from(keyCode: keyCode, modifiers: control ? .control : [], supportsDetailScroll: supportsDetailScroll)
    }
}

/// Hosts SwiftUI finder content in a centered `FloatingPanel`, managing focus-loss
/// dismissal, safe key-monitor lifecycle, exact modifier matching, and IME
/// composition pass-through.
@MainActor
final class FloatingPanelHost {
    let panel: FloatingPanel
    private let supportsDetailScroll: Bool
    nonisolated(unsafe) private var keyMonitor: Any?
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?
    private var isPresented = false

    var onCommand: ((FinderCommand) -> Void)?
    var onHide: (() -> Void)?

    var isVisible: Bool { panel.isVisible }

    init(contentSize: NSSize, supportsDetailScroll: Bool = false) {
        self.panel = FloatingPanel(contentSize: contentSize)
        self.supportsDetailScroll = supportsDetailScroll

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPresented else { return }
                self.hide()
            }
        }
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    func setContent<Content: View>(_ view: Content) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = panel.contentLayoutRect
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
    }

    func show() {
        removeKeyMonitor()
        centerOnActiveScreen()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        guard panel.isKeyWindow else {
            panel.orderOut(nil)
            isPresented = false
            onHide?()
            return
        }

        isPresented = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Keep `self is nil` distinct from `handle returned nil`: optional
            // chaining would flatten both to nil and leak swallowed keys.
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func hide() {
        guard isPresented || panel.isVisible || keyMonitor != nil else { return }
        isPresented = false
        removeKeyMonitor()
        if panel.isVisible {
            panel.orderOut(nil)
        }
        onHide?()
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard panel.isKeyWindow, event.window === panel else { return event }
        if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }
        guard let command = FinderCommand.from(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            supportsDetailScroll: supportsDetailScroll
        ) else {
            return event
        }
        onCommand?(command)
        return nil
    }

    private func centerOnActiveScreen() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2
        ))
    }
}

/// A borderless, non-activating panel with a transparent background so the
/// SwiftUI content's rounded material shows through with a drop shadow.
final class FloatingPanel: NSPanel {
    init(contentSize: NSSize = FinderPanelSize.history) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        animationBehavior = .utilityWindow
    }

    // Borderless panels can't become key unless we opt in; needed for buttons
    // and the Escape monitor to work.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
