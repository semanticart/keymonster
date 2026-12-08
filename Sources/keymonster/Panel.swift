import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "panel")

/// Hosts `MenuContent` in a borderless, floating panel that appears centered on
/// the active screen. Toggled from the menu-bar status item; dismissed on Escape
/// or when the user clicks away.
@MainActor
final class PanelController {
    private let host: FloatingPanelHost
    private let viewModel: HistoryViewModel

    /// The app that was frontmost when the panel opened, so auto-paste can return
    /// focus to it. Captured before we activate ourselves.
    private var previousApp: NSRunningApplication?
    /// Avoids re-prompting for Accessibility on every untrusted paste in a session.
    private var didRequestAccess = false

    var isActive: Bool { host.isVisible }

    init(history: ClipboardHistory) {
        host = FloatingPanelHost(contentSize: FinderPanelSize.history, supportsDetailScroll: true)
        viewModel = HistoryViewModel(history: history)

        host.onCommand = { [weak self] command in
            self?.handle(command)
        }
        host.onHide = { [weak self] in
            self?.previousApp = nil
            self?.viewModel.didDismiss()
        }

        let root = MenuContent(history: history, model: viewModel) { [weak self] item in
            self?.activate(item)
        }
        host.setContent(root)
    }

    func toggle() {
        if host.isVisible { dismiss() } else { show() }
    }

    func dismiss() {
        log.debug("hide panel")
        host.hide()
    }

    private func show() {
        log.debug("show panel")
        viewModel.prepareForPresentation()
        previousApp = NSWorkspace.shared.frontmostApplication
        host.show()
    }

    private func handle(_ command: FinderCommand) {
        switch command {
        case .dismiss:
            dismiss()
        case .moveSelection(let delta):
            viewModel.moveSelection(by: delta)
        case .scrollDetail(let steps):
            viewModel.scrollDetail(by: CGFloat(steps) * viewModel.detailScrollStep)
        case .activate:
            if let item = viewModel.selectedItem {
                activate(item)
            }
        }
    }

    private func activate(_ item: ClipItem) {
        let target = previousApp
        copyToPasteboard(item, history: viewModel.history)
        dismiss()
        pasteIfEnabled(into: target)
    }

    /// After the selection is on the pasteboard, paste it into the prior app if
    /// auto-paste is on. If access is missing, prompt once and leave it copied.
    private func pasteIfEnabled(into target: NSRunningApplication?) {
        guard AppSettings.shared.autoPaste else { return }
        if Paster.isTrusted {
            Paster.paste(into: target)
        } else if !didRequestAccess {
            didRequestAccess = true
            log.info("auto-paste on but Accessibility not granted; prompting")
            Paster.requestAccess()
        }
    }
}
