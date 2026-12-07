import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "menufinder")

/// Hosts `MenuFinderContent` in a floating, centered panel that lists the
/// frontmost app's menu items for fuzzy search. Triggered by a global shortcut;
/// Return (or clicking a row) presses the highlighted item back in that app.
@MainActor
final class MenuFinderController {
    private let host: FloatingPanelHost
    private let viewModel = MenuFinderViewModel()

    /// The app that was frontmost when the panel opened — the one whose menus we
    /// scanned and the one we press the item back into. Captured before we
    /// activate ourselves and steal focus.
    private var previousApp: NSRunningApplication?
    /// Pressable AX element for each scanned item, keyed by `MenuBarItem.id`.
    private var elements: [Int: AXUIElement] = [:]
    /// Avoids re-prompting for Accessibility on every press in a session.
    private var didRequestAccess = false

    var isActive: Bool { host.isVisible }

    init() {
        host = FloatingPanelHost(contentSize: FinderPanelSize.compact)
        host.onCommand = { [weak self] command in
            self?.handle(command)
        }
        host.onHide = { [weak self] in
            self?.elements = [:]
            self?.previousApp = nil
        }

        let root = MenuFinderContent(model: viewModel) { [weak self] item in
            self?.activate(item)
        }
        host.setContent(root)
    }

    func toggle() {
        if host.isVisible { dismiss() } else { show() }
    }

    func dismiss() {
        log.debug("hide menu finder")
        host.hide()
    }

    private func show() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              !AXClient.isOwnProcess(app) else { return }

        // Reading another app's menus needs Accessibility access. Without it the
        // scan comes back empty, so prompt once and don't bother showing the panel.
        guard Paster.isTrusted else {
            log.info("menu finder needs Accessibility; prompting")
            if !didRequestAccess {
                didRequestAccess = true
                Paster.requestAccess()
            }
            return
        }

        log.debug("show menu finder for \(app.bundleIdentifier ?? "?")")
        previousApp = app
        let scan = AXMenuBarScanner.scan(app: app)
        elements = scan?.elements ?? [:]
        viewModel.present(items: scan?.items ?? [], appName: scan?.appName ?? app.localizedName ?? "")
        host.show()
    }

    private func handle(_ command: FinderCommand) {
        switch command {
        case .dismiss:
            dismiss()
        case .moveSelection(let delta):
            viewModel.moveSelection(by: delta)
        case .scrollDetail:
            break
        case .activate:
            if let item = viewModel.activateSelection() {
                activate(item)
            }
        }
    }

    private func activate(_ item: MenuBarItem) {
        guard let element = elements[item.id] else { return }
        let target = previousApp
        dismiss()
        press(element, into: target)
    }

    /// Return focus to the app the menu belongs to, then press the item — some
    /// menu actions operate on that app's key window, so it must be frontmost.
    private func press(_ element: AXUIElement, into app: NSRunningApplication?) {
        if let app {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            AXMenuBarScanner.press(element)
        }
    }
}
