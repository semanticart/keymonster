import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "editor")

/// "Edit in Editor": hands the focused text field's contents to the user's
/// editor and puts the result back, the way `git commit` hands a message to
/// `$EDITOR`. The hotkey captures the field and its text, writes the text to a
/// file, and runs the editor on it — directly for GUI editors that wait
/// (`code --wait`), or inside a terminal window for the vim-shaped ones.
/// When the editor exits 0, the file's contents replace the field's text; any
/// other exit (`:cq`, a crash) leaves the field untouched, as git would abort
/// the commit. An unchanged file also leaves the field alone.
///
/// The text is written back with a single AX value write when the field takes
/// one, verified by reading it back; otherwise, if the field still has focus,
/// by select-all and paste. If focus moved on, the edited text is left on the
/// clipboard rather than pasted somewhere unintended. Both the capture and
/// the verification read the field's paragraphs rather than its raw value,
/// because Chromium's raw value loses blank lines (see `ParagraphText`).
///
/// The pure pieces live in `ExternalEditor.swift`, and the editor process/
/// terminal lifecycle lives in `EditorSessionRunner.swift`.
@MainActor
final class ExternalEditorController {
    /// The name failures are logged under (see `ScriptLog`) and Settings
    /// matches on to surface them beside the feature's own controls.
    static let logName = "Edit in Editor"

    private struct EditContext {
        let id = UUID()
        let app: NSRunningApplication?
        let element: AXUIElement
        let original: String
        let addedTrailingNewline: Bool
        let textFile: URL
    }

    private let dependencies: Dependencies
    private let runner: EditorSessionRunner
    private var pendingWriteBackID: UUID?

    /// How the user hears about a failure; injectable for tests.
    var reportFailure: (String) -> Void = { detail in
        ScriptLog.shared.record(script: ExternalEditorController.logName, detail: detail)
        NSSound.beep()
    }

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

    /// How long the target app gets to come forward before the text is
    /// written back into it.
    private let activationDelay: TimeInterval = 0.15

    var terminalQuitDelay: TimeInterval {
        get { runner.terminalQuitDelay }
        set { runner.terminalQuitDelay = newValue }
    }

    var isActive: Bool { runner.isActive || pendingWriteBackID != nil }

    /// Fired by the global hotkey. Pressing it while an edit is still open
    /// abandons that one — its editor stays up, but whatever it writes is
    /// ignored — and starts a fresh edit of whatever is focused now.
    func trigger() {
        if runner.isActive {
            log.info("abandoning pending edit")
            runner.cancel()
        }
        pendingWriteBackID = nil
        start()
    }

    // MARK: - Capture

    private func start() {
        guard dependencies.isTrusted() else { dependencies.requestAccess(); return }
        guard let focus = dependencies.focusedField() else {
            log.info("no focused text field to edit")
            NSSound.beep()
            return
        }

        // The paragraph-aware read, not `focus.value`: Chromium's raw value
        // drops blank lines, and the editor should see the field as it looks.
        let original = dependencies.wholeValue(focus.element) ?? focus.value
        let outbound = EditorRoundTrip.outbound(original)

        let directory: URL
        do {
            directory = try EditorSessionRunner.makePrivateDirectory(prefix: "keymonster-edit")
        } catch {
            reportFailure("could not create a temporary directory: \(error.localizedDescription)")
            return
        }

        let textFile = directory.appendingPathComponent("text.txt")
        do {
            try EditorSessionRunner.writePrivateFile(outbound.fileContents, to: textFile, permissions: 0o600)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            reportFailure("could not write the text to a temporary file: \(error.localizedDescription)")
            return
        }

        let context = EditContext(
            app: dependencies.frontmostApplication(),
            element: focus.element,
            original: original,
            addedTrailingNewline: outbound.addedTrailingNewline,
            textFile: textFile
        )
        let appName = context.app?.localizedName ?? "?"
        log.info("edit \(context.id) captured \(original.count) characters from \(appName, privacy: .public)")

        runner.start(targetFile: textFile, tempDirectory: directory, logTag: "edit") { [weak self] outcome in
            self?.handleOutcome(outcome, context: context)
        }
    }

    // MARK: - Finish

    private func handleOutcome(_ outcome: EditorSessionRunner.Outcome, context: EditContext) {
        switch outcome {
        case .failed(let message):
            log.error("edit \(context.id) failed: \(message, privacy: .public)")
            reportFailure(message)
        case .terminalClosed:
            log.info("edit \(context.id): terminal closed before editor exited")
            reportFailure("the terminal closed before the editor exited")
        case .completed(let status, let stderr):
            guard status == 0 else {
                log.info("edit \(context.id): editor exited \(status); leaving the field untouched")
                reportFailure(stderr.isEmpty ? "editor exited \(status)" : "editor exited \(status): \(stderr)")
                return
            }
            guard let contents = try? String(contentsOf: context.textFile, encoding: .utf8) else {
                reportFailure("could not read the edited text back")
                return
            }
            let edited = EditorRoundTrip.inbound(contents, addedTrailingNewline: context.addedTrailingNewline)
            guard edited != context.original else {
                log.info("edit \(context.id): unchanged")
                context.app?.activate()
                return
            }
            writeBack(edited, context: context)
        }
    }

    // MARK: - Write back

    private func writeBack(_ text: String, context: EditContext) {
        // Bring the app forward first: the AX write works either way, but the
        // paste fallback needs the field frontmost, and the user wants to be
        // back in it regardless.
        context.app?.activate()
        let writeBackID = context.id
        pendingWriteBackID = writeBackID
        DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pendingWriteBackID == writeBackID else { return }
                self.pendingWriteBackID = nil
                self.replace(text, in: context)
            }
        }
    }

    private func replace(_ text: String, in context: EditContext) {
        if dependencies.setValue(context.element, text) {
            log.info("edit \(context.id): replaced via AX value")
            return
        }
        guard dependencies.isFocused(context.element) else {
            dependencies.leaveOnClipboard(text)
            reportFailure("the field lost focus before the text could be put back; "
                + "the edited text is on the clipboard")
            return
        }
        log.info("edit \(context.id): field rejected the AX write; pasting instead")
        dependencies.replaceAllByPasting(text)
    }
}

// MARK: - Dependencies

extension ExternalEditorController {
    /// The live edges of an edit — trust, focus, the field's reads and writes,
    /// settings, the login shell — as closures, so the whole capture → editor →
    /// write-back decision can be driven in a test against a fake field with
    /// no accessibility grant and no login shell. Defaults are the real thing.
    struct Dependencies {
        var isTrusted: @MainActor () -> Bool = { Paster.isTrusted }
        var requestAccess: @MainActor () -> Void = { _ = Paster.requestAccess() }
        var focusedField: @MainActor () -> AXFocusedText.Focus? = { AXFocusedText.focused() }
        var wholeValue: @MainActor (AXUIElement) -> String? = { AXFocusedText.wholeValue(of: $0) }
        var setValue: @MainActor (AXUIElement, String) -> Bool = { AXFocusedText.setValue($0, to: $1) }
        var isFocused: @MainActor (AXUIElement) -> Bool = { AXFocusedText.isFocused($0) }
        var replaceAllByPasting: @MainActor (String) -> Void = { Paster.replaceAll(with: $0) }
        /// Where the edited text goes when it can't be put back: the clipboard.
        var leaveOnClipboard: @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        var frontmostApplication: @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        }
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
