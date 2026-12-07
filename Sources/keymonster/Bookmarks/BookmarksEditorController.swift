import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "bookmarks.editor")

/// "Edit Bookmarks": opens the bookmarks CSV file (see `BookmarksStore`)
/// directly in the user's configured editor — the same `$EDITOR`/terminal
/// settings as "Edit in Editor" (`AppSettings.editorCommand`/`.editorTerminal`/
/// `.quitEditorTerminal`) — and waits for it to exit. Bookmarks are edited by
/// hand in the file rather than through in-app rows.
///
/// Shares the launcher/polling/cleanup machinery in `EditorSessionRunner` with
/// `ExternalEditorController`.
@MainActor
final class BookmarksEditorController {
    /// The name failures are logged under (see `ScriptLog`) and Settings
    /// matches on to surface them beside this feature's own controls.
    static let logName = "Edit Bookmarks"

    /// Shared, unlike `ExternalEditorController`: both the global hotkey and
    /// the "Edit Bookmarks…" button in Settings need to drive the same edit.
    static let shared = BookmarksEditorController()

    private let dependencies: Dependencies
    private let runner: EditorSessionRunner

    /// How the user hears about a failure; injectable for tests.
    var reportFailure: (String) -> Void = { detail in
        ScriptLog.shared.record(script: BookmarksEditorController.logName, detail: detail)
        NSSound.beep()
    }

    /// Called after the editor exits cleanly, so a listener (the Settings tab)
    /// can refresh what it shows.
    var onFinish: () -> Void = {}

    init(dependencies: Dependencies = Dependencies()) {
        self.dependencies = dependencies
        self.runner = EditorSessionRunner(environment: EditorSessionRunner.Environment(
            editorCommand: dependencies.editorCommand,
            editorTerminal: dependencies.editorTerminal,
            quitTerminalWhenDone: dependencies.quitTerminalWhenDone,
            terminalAppURL: dependencies.terminalAppURL,
            openTerminal: dependencies.openTerminal,
            loginEnvironment: dependencies.loginEnvironment
        ))
    }

    var terminalQuitDelay: TimeInterval {
        get { runner.terminalQuitDelay }
        set { runner.terminalQuitDelay = newValue }
    }

    var isActive: Bool { runner.isActive }

    /// Opens the bookmarks file in the user's editor. Unlike
    /// `ExternalEditorController.trigger()`, a re-trigger while an edit is
    /// already open is a no-op rather than abandon-and-restart: there's only
    /// ever one file, so restarting would capture nothing new.
    func trigger() {
        guard !isActive else {
            log.info("bookmarks edit already in progress")
            return
        }
        start()
    }

    // MARK: - Start

    private func start() {
        let bookmarksURL = dependencies.bookmarksFileURL()
        do {
            try BookmarksStore.ensureExists(at: bookmarksURL)
        } catch {
            reportFailure("could not create the bookmarks file: \(error.localizedDescription)")
            return
        }
        let directory: URL
        do {
            directory = try EditorSessionRunner.makePrivateDirectory(prefix: "keymonster-bookmarks-edit")
        } catch {
            reportFailure("could not create a working directory: \(error.localizedDescription)")
            return
        }

        log.info("bookmarks edit started")
        runner.start(
            targetFile: bookmarksURL, tempDirectory: directory, logTag: "bookmarks edit"
        ) { [weak self] outcome in
            self?.handleOutcome(outcome)
        }
    }

    private func handleOutcome(_ outcome: EditorSessionRunner.Outcome) {
        switch outcome {
        case .failed(let message):
            log.error("bookmarks edit failed: \(message, privacy: .public)")
            reportFailure(message)
        case .terminalClosed:
            log.info("bookmarks edit: terminal closed before editor exited")
            onFinish()
        case .completed(let status, let stderr):
            guard status == 0 else {
                log.info("bookmarks edit: editor exited \(status)")
                reportFailure(stderr.isEmpty ? "editor exited \(status)" : "editor exited \(status): \(stderr)")
                return
            }
            log.info("bookmarks edit: done")
            onFinish()
        }
    }
}

// MARK: - Dependencies

extension BookmarksEditorController {
    /// The live edges of an edit — settings, the login shell, opening a
    /// terminal — as closures, so the launch/poll/quit flow can be driven in a
    /// test with no login shell and a fake terminal. Defaults are the real
    /// thing, and deliberately read the *same* `AppSettings` editor settings as
    /// `ExternalEditorController.Dependencies` — bookmarks don't get their own.
    struct Dependencies {
        /// Where the bookmarks file lives; overridden in tests to a scratch
        /// file instead of the real `BookmarksStore.defaultURL()`.
        var bookmarksFileURL: @MainActor () -> URL = { BookmarksStore.defaultURL() }
        var editorCommand: @MainActor () -> String = { AppSettings.shared.editorCommand }
        var editorTerminal: @MainActor () -> AppRef? = { AppSettings.shared.editorTerminal }
        var quitTerminalWhenDone: @MainActor () -> Bool = { AppSettings.shared.quitEditorTerminal }
        var terminalAppURL: @MainActor (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
        /// Opens the terminal on the wrapper script; see `TerminalOpener`.
        var openTerminal: @MainActor (TerminalLaunch, URL, String) async throws -> TerminalInstance? = {
            try await TerminalOpener.open($0, app: $1, script: $2)
        }
        /// Runs off the main thread, since it may block on the login shell.
        var loginEnvironment: @Sendable () -> [String: String] = { LoginShellEnvironment.cached() }
    }
}
