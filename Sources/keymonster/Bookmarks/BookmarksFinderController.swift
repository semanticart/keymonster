import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "bookmarks")

/// Hosts `BookmarksFinderContent` in a floating, centered panel that lists
/// bookmarks loaded from the CSV file (see `BookmarksStore`) for fuzzy search
/// by title. Triggered by a global shortcut; Return (or clicking a row) opens
/// the highlighted bookmark's url in the default browser.
@MainActor
final class BookmarksFinderController {
    private let host: FloatingPanelHost
    private let viewModel = BookmarksFinderViewModel()

    var isActive: Bool { host.isVisible }

    init() {
        host = FloatingPanelHost(contentSize: FinderPanelSize.compact)
        host.onCommand = { [weak self] command in
            self?.handle(command)
        }

        let root = BookmarksFinderContent(model: viewModel) { [weak self] bookmark in
            self?.open(bookmark)
        }
        host.setContent(root)
    }

    func toggle() {
        if host.isVisible { dismiss() } else { show() }
    }

    func dismiss() {
        log.debug("hide bookmarks finder")
        host.hide()
    }

    private func show() {
        log.debug("show bookmarks finder")
        try? BookmarksStore.ensureExists()
        var providers: [SuggestionProvider] = ProviderStore.loadCached()
        if AppSettings.shared.appsInPalette { providers.append(ApplicationsProvider.cached()) }
        viewModel.present(bookmarks: BookmarksStore.load(), providers: providers)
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
            open(viewModel.activateSelection())
        }
    }

    private func open(_ bookmark: Bookmark?) {
        guard let bookmark, let url = bookmark.resolvedURL else {
            NSSound.beep()
            return
        }
        dismiss()
        if let scriptPath = bookmark.scriptPath {
            ScriptRunner().run(ScriptShortcut(path: scriptPath))
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
