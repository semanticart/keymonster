import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "editor.runner")

/// Shared launcher and lifecycle manager for running an external editor on a
/// file — either directly (GUI editors like `code --wait`) or inside a terminal
/// window via `EditorWrapperScript` + status-file polling.
@MainActor
final class EditorSessionRunner {
    struct Environment {
        var editorCommand: @MainActor () -> String = { AppSettings.shared.editorCommand }
        var editorTerminal: @MainActor () -> AppRef? = { AppSettings.shared.editorTerminal }
        var quitTerminalWhenDone: @MainActor () -> Bool = { AppSettings.shared.quitEditorTerminal }
        var terminalAppURL: @MainActor (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
        var openTerminal: @MainActor (TerminalLaunch, URL, String) async throws -> TerminalInstance? = {
            try await TerminalOpener.open($0, app: $1, script: $2)
        }
        var loginEnvironment: @Sendable () -> [String: String] = { LoginShellEnvironment.cached() }
    }

    enum Outcome: Equatable {
        case completed(status: Int32, stderr: String)
        case failed(String)
        case terminalClosed
    }

    private final class Session {
        let id = UUID()
        let logTag: String
        let targetFile: URL
        let tempDirectory: URL
        let startedAt = Date()
        let onComplete: @MainActor (Outcome) -> Void
        var poll: Timer?
        var terminal: TerminalInstance?

        init(
            logTag: String,
            targetFile: URL,
            tempDirectory: URL,
            onComplete: @escaping @MainActor (Outcome) -> Void
        ) {
            self.logTag = logTag
            self.targetFile = targetFile
            self.tempDirectory = tempDirectory
            self.onComplete = onComplete
        }

        var statusFile: URL { tempDirectory.appendingPathComponent("status") }
        var pidFile: URL { tempDirectory.appendingPathComponent("pid") }
        var scriptFile: URL { tempDirectory.appendingPathComponent(EditorWrapperScript.fileName) }
    }

    private let environment: Environment
    private var session: Session?
    nonisolated(unsafe) private var activePoll: Timer?

    private let pollInterval: TimeInterval = 0.25
    var terminalQuitDelay: TimeInterval = 0.5
    /// Max wait for a `.document` terminal to start running the wrapper before assuming launch was cancelled.
    var documentLaunchTimeout: TimeInterval = 30

    var isActive: Bool { session != nil }

    init(environment: Environment) {
        self.environment = environment
    }

    deinit {
        activePoll?.invalidate()
    }

    func start(
        targetFile: URL,
        tempDirectory: URL,
        logTag: String,
        onComplete: @escaping @MainActor (Outcome) -> Void
    ) {
        cancel()

        let session = Session(
            logTag: logTag, targetFile: targetFile, tempDirectory: tempDirectory, onComplete: onComplete
        )
        let configuredEditor = environment.editorCommand()
        let terminal = environment.editorTerminal()
        let terminalURL = terminal.flatMap { environment.terminalAppURL($0.bundleID) }
        if let terminal, terminalURL == nil {
            cleanUp(tempDirectory)
            onComplete(.failed("terminal app \(terminal.name) is not installed"))
            return
        }

        self.session = session
        let id = session.id
        let loadEnvironment = environment.loginEnvironment

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let shellEnv = loadEnvironment()
            Task { @MainActor [weak self] in
                self?.launchWithEnvironment(
                    id, shellEnv: shellEnv, configuredEditor: configuredEditor,
                    terminal: terminal, terminalURL: terminalURL
                )
            }
        }
    }

    func cancel() {
        activePoll?.invalidate()
        activePoll = nil
        guard let session else { return }
        session.poll?.invalidate()
        self.session = nil
        cleanUp(session.tempDirectory)
    }

    // MARK: - Launch

    private func launchWithEnvironment(
        _ id: UUID,
        shellEnv: [String: String],
        configuredEditor: String,
        terminal: AppRef?,
        terminalURL: URL?
    ) {
        guard let session, session.id == id else { return }
        guard let editor = EditorCommand.resolve(configured: configuredEditor, environment: shellEnv) else {
            finish(id, outcome: .failed(
                "no editor configured: set one in Settings, "
                + "or export $\(EditorCommand.environmentVariable), $VISUAL, or $EDITOR in your shell"
            ))
            return
        }

        let script = EditorWrapperScript.render(
            editor: editor,
            textFile: session.targetFile.path,
            statusFile: session.statusFile.path,
            path: shellEnv["PATH"],
            pidFile: session.pidFile.path
        )
        do {
            try Self.writePrivateFile(script, to: session.scriptFile, permissions: 0o700)
        } catch {
            finish(id, outcome: .failed("could not write the editor script: \(error.localizedDescription)"))
            return
        }
        log.info("\(session.logTag, privacy: .public) \(id) running editor: \(editor, privacy: .public)")

        if let terminal, let terminalURL {
            Task { @MainActor [weak self] in
                await self?.launchInTerminal(
                    id, terminal: terminal, appURL: terminalURL,
                    scriptPath: session.scriptFile.path, tempDirectory: session.tempDirectory
                )
            }
        } else {
            let scriptPath = session.scriptFile.path
            let statusPath = session.statusFile.path
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                Self.launchDirectly(
                    scriptPath: scriptPath, statusPath: statusPath, environment: shellEnv
                ) { outcome in
                    Task { @MainActor [weak self] in
                        self?.finish(id, outcome: outcome)
                    }
                }
            }
        }
    }

    private func launchInTerminal(
        _ id: UUID, terminal: AppRef, appURL: URL, scriptPath: String, tempDirectory: URL
    ) async {
        let launch = TerminalLaunch.make(bundleID: terminal.bundleID, script: scriptPath)
        let instance: TerminalInstance?
        do {
            instance = try await environment.openTerminal(launch, appURL, scriptPath)
        } catch {
            finish(id, outcome: .failed("could not open \(terminal.name): \(error.localizedDescription)"))
            return
        }
        guard let session, session.id == id else {
            instance?.terminate()
            cleanUp(tempDirectory)
            return
        }
        if let instance {
            let pid = instance.processIdentifier
            log.info("\(session.logTag, privacy: .public) \(id) started \(terminal.name, privacy: .public) pid \(pid)")
        }
        session.terminal = instance
        pollForStatus(id)
    }

    private func pollForStatus(_ id: UUID) {
        guard let session, session.id == id else { return }
        let launchTimeout = documentLaunchTimeout
        let timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.session, session.id == id else {
                    return
                }
                if let status = Self.readStatus(at: session.statusFile.path) {
                    self.finish(id, outcome: .completed(status: status, stderr: ""))
                } else if session.terminal?.isTerminated == true {
                    self.finish(id, outcome: .terminalClosed)
                } else if session.terminal == nil {
                    if let pid = Self.readPID(at: session.pidFile.path) {
                        if kill(pid, 0) != 0 && errno == ESRCH {
                            if let status = Self.readStatus(at: session.statusFile.path) {
                                self.finish(id, outcome: .completed(status: status, stderr: ""))
                            } else {
                                self.finish(id, outcome: .terminalClosed)
                            }
                        }
                    } else if Date().timeIntervalSince(session.startedAt) >= launchTimeout {
                        self.finish(id, outcome: .terminalClosed)
                    }
                }
            }
        }
        session.poll = timer
        activePoll = timer
    }

    private func quitTerminalIfOwned(_ session: Session) {
        guard let terminal = session.terminal, !terminal.isTerminated,
              environment.quitTerminalWhenDone() else { return }
        let id = session.id
        let logTag = session.logTag
        DispatchQueue.main.asyncAfter(deadline: .now() + terminalQuitDelay) {
            let outcome = terminal.terminate() ? "quit" : "would not quit"
            let pid = terminal.processIdentifier
            log.info("\(logTag, privacy: .public) \(id): terminal pid \(pid) \(outcome, privacy: .public)")
        }
    }

    private func finish(_ id: UUID, outcome: Outcome) {
        guard let session = takeSession(id) else { return }
        if case .completed = outcome {
            quitTerminalIfOwned(session)
        }
        session.onComplete(outcome)
        cleanUp(session.tempDirectory)
    }

    private func takeSession(_ id: UUID) -> Session? {
        guard let session, session.id == id else {
            log.debug("ignoring result for stale \(id)")
            return nil
        }
        session.poll?.invalidate()
        activePoll = nil
        self.session = nil
        return session
    }

    private func cleanUp(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }
}

extension EditorSessionRunner {
    static func makePrivateDirectory(prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    static func writePrivateFile(_ contents: String, to url: URL, permissions: Int) throws {
        let created = FileManager.default.createFile(
            atPath: url.path,
            contents: Data(contents.utf8),
            attributes: [.posixPermissions: permissions]
        )
        if !created {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private nonisolated static func launchDirectly(
        scriptPath: String,
        statusPath: String,
        environment: [String: String],
        completion: (Outcome) -> Void
    ) {
        let output: Subprocess.Output
        do {
            output = try Subprocess.run(
                URL(fileURLWithPath: "/bin/sh"),
                arguments: [scriptPath],
                environment: environment,
                currentDirectory: FileManager.default.homeDirectoryForCurrentUser,
                captureStdout: false,
                captureStderr: true
            )
        } catch {
            completion(.failed("could not run the editor: \(error.localizedDescription)"))
            return
        }
        let status = readStatus(at: statusPath) ?? output.status
        let stderr = String(data: output.stderr, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        completion(.completed(status: status, stderr: stderr))
    }

    private nonisolated static func readStatus(at path: String) -> Int32? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private nonisolated static func readPID(at path: String) -> pid_t? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        guard let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
        return pid
    }
}
