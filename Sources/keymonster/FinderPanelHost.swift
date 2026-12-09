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

/// Minimal window surface `FloatingPanelHost` drives, so tests can verify
/// activation and focus-loss transitions without WindowServer.
@MainActor
protocol FloatingPanelWindow: AnyObject {
    var isVisible: Bool { get }
    var isKeyWindow: Bool { get }
    var frame: NSRect { get }
    var contentLayoutRect: NSRect { get }
    var contentView: NSView? { get set }
    var firstResponder: NSResponder? { get }
    func setFrameOrigin(_ point: NSPoint)
    func makeKeyAndOrderFront(_ sender: Any?)
    func orderOut(_ sender: Any?)
}

/// Hosts SwiftUI finder content in a centered `FloatingPanel`, managing focus-loss
/// dismissal, safe key-monitor lifecycle, exact modifier matching, and IME
/// composition pass-through.
@MainActor
final class FloatingPanelHost {
    /// Live AppKit/timing hooks used by `FloatingPanelHost`, injectable for tests.
    struct Dependencies {
        var notificationCenter: NotificationCenter = .default
        var isAppActive: @MainActor () -> Bool = { NSApp?.isActive ?? false }
        var activateApp: @MainActor () -> Void = { NSApp?.activate(ignoringOtherApps: true) }
        var activeScreenVisibleFrame: @MainActor () -> NSRect? = {
            (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        }
        var addLocalKeyMonitor: @MainActor (@escaping @MainActor (NSEvent) -> NSEvent?) -> Any? = { handler in
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handler(event)
            }
        }
        var removeMonitor: (Any) -> Void = { NSEvent.removeMonitor($0) }
        var activationGraceDuration: TimeInterval = 0.3
        var scheduleAfter: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void = { delay, work in
            let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        }
    }

    let panel: FloatingPanelWindow
    private let supportsDetailScroll: Bool
    private let dependencies: Dependencies
    private let notificationCenter: NotificationCenter
    nonisolated(unsafe) private let removeMonitor: (Any) -> Void
    nonisolated(unsafe) private var keyMonitor: Any?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var cancelActivationGrace: (() -> Void)?
    private var isPresented = false
    private var isShowing = false
    private var awaitingActivation = false

    var onCommand: ((FinderCommand) -> Void)?
    var onCustomKeyEvent: ((NSEvent) -> Bool)?
    var onHide: (() -> Void)?

    var isVisible: Bool { panel.isVisible }

    init(
        panel: FloatingPanelWindow,
        supportsDetailScroll: Bool = false,
        dependencies: Dependencies = Dependencies()
    ) {
        self.panel = panel
        self.supportsDetailScroll = supportsDetailScroll
        self.dependencies = dependencies
        self.notificationCenter = dependencies.notificationCenter
        self.removeMonitor = dependencies.removeMonitor
        installObservers(on: dependencies.notificationCenter)
    }

    convenience init(
        contentSize: NSSize,
        supportsDetailScroll: Bool = false,
        dependencies: Dependencies = Dependencies()
    ) {
        self.init(
            panel: FloatingPanel(contentSize: contentSize),
            supportsDetailScroll: supportsDetailScroll,
            dependencies: dependencies
        )
    }

    deinit {
        cancelActivationGrace?()
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
        if let keyMonitor {
            removeMonitor(keyMonitor)
        }
    }

    func setContent<Content: View>(_ view: Content) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = panel.contentLayoutRect
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
    }

    func show() {
        cancelPendingActivationGrace()
        removeKeyMonitor()
        isShowing = true
        defer { isShowing = false }

        let needsActivation = !dependencies.isAppActive()
        awaitingActivation = needsActivation
        if needsActivation {
            cancelActivationGrace = dependencies.scheduleAfter(dependencies.activationGraceDuration) { [weak self] in
                guard let self else { return }
                self.awaitingActivation = false
                self.cancelActivationGrace = nil
            }
        }

        isPresented = true
        centerOnActiveScreen()
        dependencies.activateApp()
        panel.makeKeyAndOrderFront(nil)

        keyMonitor = dependencies.addLocalKeyMonitor { [weak self] event in
            // Keep `self is nil` distinct from `handle returned nil`: optional
            // chaining would flatten both to nil and leak swallowed keys.
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func hide() {
        guard isPresented || panel.isVisible || keyMonitor != nil || awaitingActivation else { return }
        isPresented = false
        awaitingActivation = false
        cancelPendingActivationGrace()
        removeKeyMonitor()
        if panel.isVisible {
            panel.orderOut(nil)
        }
        onHide?()
    }

    private func installObservers(on center: NotificationCenter) {
        let resignKey = center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWindowDidResignKey() }
        }
        let didBecomeActive = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleAppDidBecomeActive() }
        }
        let didResignActive = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleAppDidResignActive() }
        }
        observers = [resignKey, didBecomeActive, didResignActive]
    }

    private func handleWindowDidResignKey() {
        // Ignore transient key resignations while `show()` is in flight or
        // while async app activation is still completing (another window in our
        // app may briefly become key before our panel).
        guard isPresented, !isShowing, !awaitingActivation else { return }
        hide()
    }

    private func handleAppDidBecomeActive() {
        guard awaitingActivation else { return }
        awaitingActivation = false
        cancelPendingActivationGrace()
        guard isPresented, !isShowing else { return }
        if !panel.isKeyWindow {
            isShowing = true
            defer { isShowing = false }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func handleAppDidResignActive() {
        guard isPresented, !isShowing, !awaitingActivation else { return }
        hide()
    }

    private func cancelPendingActivationGrace() {
        cancelActivationGrace?()
        cancelActivationGrace = nil
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard panel.isKeyWindow, event.window === panel else { return event }
        if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }
        if let onCustomKeyEvent, onCustomKeyEvent(event) {
            return nil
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
        guard let visible = dependencies.activeScreenVisibleFrame() else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2
        ))
    }
}

/// A borderless, non-activating panel with a transparent background so the
/// SwiftUI content's rounded material shows through with a drop shadow.
final class FloatingPanel: NSPanel, FloatingPanelWindow {
    init(contentSize: NSSize = FinderPanelSize.history) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        hidesOnDeactivate = false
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
