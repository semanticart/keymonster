import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints.kitty")

/// Reads the frontmost kitty window's screen text through kitty's remote
/// control, which is how hint mode finds URLs and OSC 8 hyperlinks in a
/// terminal whose accessibility tree is just one opaque text area.
///
/// Needs `listen_on unix:/tmp/kitty` (kitty appends the pid) alongside
/// `allow_remote_control` in kitty.conf: an app outside kitty has no tty to
/// talk over, so it needs the socket.
enum KittyRemote {
    static let bundleID = "net.kovidgoyal.kitty"

    /// What a screen read returns: the text with escapes (`--ansi` keeps OSC 8
    /// hyperlink targets) and the window's size in cells.
    struct Screen: Equatable {
        let ansiText: String
        let columns: Int
        let lines: Int
        /// The window's working directory, to resolve relative paths against.
        var cwd: String?
        var foregroundPIDs: [Int] = []
    }

    struct WindowInfo: Equatable {
        let columns: Int
        let lines: Int
        let cwd: String?
        /// Pids of the processes in the window's foreground group — how a tmux
        /// client running in it is recognized.
        var foregroundPIDs: [Int] = []
    }

    /// Runs one `kitten @` subcommand against the right kitty and returns its
    /// stdout, or nil if it failed. Injectable so `screen(run:)` is testable.
    typealias Runner = (_ subcommand: [String]) -> Data?

    static func screen(run: Runner) -> Screen? {
        guard let listing = run(["ls"]), let size = focusedWindowInfo(inLS: listing) else {
            return nil
        }
        guard let data = run(["get-text", "--match", "state:focused", "--ansi"]),
              let text = String(bytes: data, encoding: .utf8) else {
            return nil
        }
        return Screen(ansiText: text, columns: size.columns, lines: size.lines, cwd: size.cwd,
                      foregroundPIDs: size.foregroundPIDs)
    }

    /// The focused window's size in cells, from `kitten @ ls` JSON. Nil when no
    /// window is focused, or when the tab holds several windows (kitty splits):
    /// `ls` reports no pane geometry, so cell positions couldn't be placed.
    static func focusedWindowSize(inLS data: Data) -> (columns: Int, lines: Int)? {
        focusedWindowInfo(inLS: data).map { ($0.columns, $0.lines) }
    }

    /// `focusedWindowSize` plus the window's working directory.
    static func focusedWindowInfo(inLS data: Data) -> WindowInfo? {
        guard let osWindows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        for osWindow in osWindows where osWindow["is_focused"] as? Bool == true {
            let tabs = (osWindow["tabs"] as? [[String: Any]]) ?? []
            for tab in tabs where tab["is_active"] as? Bool == true {
                let windows = (tab["windows"] as? [[String: Any]]) ?? []
                guard windows.count == 1 else {
                    log.info("kitty tab has \(windows.count) windows; link hints need a single one")
                    return nil
                }
                let window = windows[0]
                guard let columns = window["columns"] as? Int,
                      let lines = window["lines"] as? Int else { return nil }
                let pids = ((window["foreground_processes"] as? [[String: Any]]) ?? [])
                    .compactMap { $0["pid"] as? Int }
                return WindowInfo(columns: columns, lines: lines, cwd: window["cwd"] as? String,
                                  foregroundPIDs: pids)
            }
        }
        return nil
    }

    /// Asks kitty to open `url` the way a click on it would — through its
    /// `open_url_with` and `open-actions.conf`, so e.g. file links still land in
    /// the user's editor overlay. False if kitty couldn't be reached.
    static func openLink(_ url: String, run: Runner) -> Bool {
        run(["action", "open_url", url]) != nil
    }

    /// How many windows each active tab holds, from `kitten @ ls` JSON — more
    /// than one means kitty splits. Unlike `focusedWindowSize`, it doesn't need
    /// kitty to be the focused app, so Settings can ask it too.
    static func activeTabWindowCounts(inLS data: Data) -> [Int] {
        guard let osWindows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        return osWindows.flatMap { ($0["tabs"] as? [[String: Any]]) ?? [] }
            .filter { $0["is_active"] as? Bool == true }
            .map { (($0["windows"] as? [[String: Any]]) ?? []).count }
    }

    /// A runner that shells out to the `kitten` inside `app`'s bundle, aimed at
    /// the socket that process is listening on. Nil when there is none (the
    /// log line says how to fix it unless `logMissingSocket` is off, as it is
    /// for the Settings check that expects this to happen).
    static func runner(
        for app: NSRunningApplication, timeout: TimeInterval = 1, logMissingSocket: Bool = true
    ) -> Runner? {
        runner(pid: app.processIdentifier, bundleURL: app.bundleURL,
               timeout: timeout, logMissingSocket: logMissingSocket)
    }

    static func runner(
        pid: pid_t, bundleURL: URL?, timeout: TimeInterval = 1, logMissingSocket: Bool = true
    ) -> Runner? {
        guard let socket = KittySocket.discover(pid: pid) else {
            if logMissingSocket {
                log.info("kitty isn't listening on a socket; add `listen_on unix:/tmp/kitty` to kitty.conf")
            }
            return nil
        }
        guard let kitten = bundleURL?.appendingPathComponent("Contents/MacOS/kitten"),
              FileManager.default.isExecutableFile(atPath: kitten.path) else {
            log.error("no kitten binary in the kitty bundle")
            return nil
        }
        return runner(kitten: kitten, socketPath: socket, timeout: timeout)
    }

    static func runner(kitten: URL, socketPath: String, timeout: TimeInterval = 1) -> Runner {
        { subcommand in
            execute(kitten, ["@", "--to", "unix:\(socketPath)"] + subcommand, timeout: timeout)
        }
    }

    /// Runs a short-lived process and returns its stdout, or nil if it failed to
    /// start, took longer than `timeout`, or exited non-zero.
    static func execute(
        _ executable: URL, _ arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval
    ) -> Data? {
        let name = executable.lastPathComponent
        let output: Subprocess.Output
        do {
            output = try Subprocess.run(
                executable,
                arguments: arguments,
                environment: environment,
                timeout: timeout,
                captureStdout: true,
                captureStderr: true
            )
        } catch {
            log.error("\(name, privacy: .public) failed to launch: \(error)")
            return nil
        }
        if output.timedOut {
            log.info("\(name, privacy: .public) timed out after \(timeout)s")
            return nil
        }
        guard output.status == 0 else {
            let stderr = String(data: output.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if stderr.isEmpty {
                log.info("\(name, privacy: .public) exited \(output.status)")
            } else {
                log.info("\(name, privacy: .public) exited \(output.status): \(stderr, privacy: .public)")
            }
            return nil
        }
        return output.stdout
    }
}

/// Turns the frontmost kitty window's links into hint targets: reads its screen
/// text, finds URLs and hyperlinks, and places them using the window's text
/// area from the accessibility tree.
@MainActor
enum KittyLinkScanner {
    /// What a scan found, and — when it found nothing — why, if kitty is set up
    /// wrong, so the user hears more than a beep.
    struct Outcome {
        var targets: [HintTarget] = []
        var issue: KittyHealth.Item?
    }

    private struct ScanTarget: Sendable {
        let pid: pid_t
        let bundleURL: URL?
        let executableURL: URL?
        let frame: CGRect?
        let backingScale: CGFloat?
    }

    /// `findFiles` adds the file paths on screen (only worth doing when a
    /// script is set to receive them). Synchronous wrapper for callers already off
    /// the main path; `scanAsync` keeps subprocesses off the main thread.
    static func scan(_ app: NSRunningApplication, findFiles: Bool = false) -> Outcome {
        guard app.bundleIdentifier == KittyRemote.bundleID else { return Outcome() }
        let target = makeTarget(for: app)
        return scanBackground(target: target, findFiles: findFiles)
    }

    static func scanAsync(_ app: NSRunningApplication, findFiles: Bool = false) async -> Outcome {
        guard app.bundleIdentifier == KittyRemote.bundleID else { return Outcome() }
        let target = makeTarget(for: app)
        return await Task.detached(priority: .userInitiated) {
            scanBackground(target: target, findFiles: findFiles)
        }.value
    }

    private static func makeTarget(for app: NSRunningApplication) -> ScanTarget {
        let frame = textAreaFrame(of: app)
        return ScanTarget(
            pid: app.processIdentifier,
            bundleURL: app.bundleURL,
            executableURL: app.executableURL,
            frame: frame,
            backingScale: frame.flatMap { KittyPadding.backingScale(at: $0) }
        )
    }

    nonisolated private static func scanBackground(target: ScanTarget, findFiles: Bool) -> Outcome {
        guard let frame = target.frame,
              let run = KittyRemote.runner(pid: target.pid, bundleURL: target.bundleURL),
              let screen = KittyRemote.screen(run: run) else {
            // Couldn't read the window: work out whether that's a setup problem.
            return Outcome(issue: KittyHealth.live(pid: target.pid, bundleURL: target.bundleURL).firstIssue)
        }
        let layout = TerminalLinks.layout(inANSI: screen.ansiText, columns: screen.columns)
        let links = TerminalLinks.find(in: layout)
        let padding = KittyPadding.of(
            pid: target.pid,
            executableURL: target.executableURL,
            frame: frame,
            foregroundPIDs: screen.foregroundPIDs,
            backingScale: target.backingScale
        )
        let grid = TerminalGrid(frame: padding.inset(frame), columns: screen.columns, lines: screen.lines)
        var targets = grid.targets(for: links)
        if findFiles { targets += grid.targets(for: files(in: screen, layout: layout)) }
        targets += grid.targets(for: bangs(in: screen, layout: layout))
        targets += grid.targets(
            for: TerminalHintProviderStore.shared.matches(in: layout, cwd: screen.cwd)
        )
        log.debug("kitty: \(targets.count) targets on a \(screen.columns)x\(screen.lines) grid")
        return Outcome(targets: targets)
    }

    /// The `! command` suggestions on `screen`, looked for pane by pane when
    /// it shows tmux, so neighbors and borders don't run into each other.
    nonisolated private static func bangs(
        in screen: KittyRemote.Screen, layout: TerminalLinks.Layout
    ) -> [BangSuggestion] {
        let panes = screen.foregroundPIDs.isEmpty ? nil : TmuxPanes.runner().flatMap {
            TmuxPanes.panes(foregroundPIDs: screen.foregroundPIDs, run: $0)
        }
        let regions = panes.map(BangSuggestions.regions(of:))
            ?? [BangSuggestions.Region(columns: 0..<screen.columns, rows: 0..<screen.lines)]
        return BangSuggestions.find(in: layout, regions: regions)
    }

    /// Types a picked suggestion into its session's input box without
    /// submitting it: through tmux to the pane it came from, else through kitty.
    static func type(_ bang: BangTarget, in app: NSRunningApplication) {
        let pid = app.processIdentifier
        let bundleURL = app.bundleURL
        Task.detached(priority: .userInitiated) {
            let typed: Bool?
            if let pane = bang.paneID {
                typed = TmuxPanes.runner().map { BangSuggestions.type(bang.command, intoPane: pane, run: $0) }
            } else {
                typed = KittyRemote.runner(pid: pid, bundleURL: bundleURL).map {
                    BangSuggestions.type(bang.command, kitty: $0)
                }
            }
            if typed != true {
                await MainActor.run {
                    log.error("couldn't type the ! suggestion")
                    NSSound.beep()
                }
            }
        }
    }

    /// Path-like text on `screen` that names a file that exists, one entry per
    /// occurrence.
    nonisolated private static func files(
        in screen: KittyRemote.Screen, layout: TerminalLinks.Layout
    ) -> [(file: FileTarget, spans: [CellSpan])] {
        let home = NSHomeDirectory()
        var existsCache: [String: Bool] = [:]
        return TerminalLinks.findPaths(in: layout).compactMap { candidate in
            guard let path = TerminalPathResolver.resolve(
                candidate.text, cwd: screen.cwd, home: home,
                exists: { resolved in
                    if let cached = existsCache[resolved] { return cached }
                    let fileExists = FileManager.default.fileExists(atPath: resolved)
                    existsCache[resolved] = fileExists
                    return fileExists
                }
            ) else { return nil }
            return (
                FileTarget(
                    path: path, line: candidate.line, column: candidate.column, printed: candidate.printedText
                ),
                candidate.spans
            )
        }
    }

    /// Hands a picked file to the user's script: path as `$1`, and the line and
    /// column, when the output gave them, in `KEYMONSTER_LINE`/`KEYMONSTER_COLUMN`.
    /// When triggered via a Shift-held intent, `KEYMONSTER_INTENT` names the
    /// chosen intent and `KEYMONSTER_KITTY_SOCKET` carries the focused kitty's
    /// remote-control socket when available.
    static func open(
        _ file: FileTarget,
        script: String,
        intent: String? = nil,
        in app: NSRunningApplication? = nil
    ) {
        var environment: [String: String] = [:]
        if let line = file.line { environment["KEYMONSTER_LINE"] = String(line) }
        if let column = file.column { environment["KEYMONSTER_COLUMN"] = String(column) }
        if let intent { environment["KEYMONSTER_INTENT"] = intent }
        if let app, let socket = KittySocket.discover(pid: app.processIdentifier) {
            environment["KEYMONSTER_KITTY_SOCKET"] = socket
        }
        ScriptRunner().run(ScriptShortcut(path: script), arguments: [file.path], environment: environment)
    }

    /// Runs a Kitty hint provider's actor script on `match.value`, passing match
    /// and action metadata in `KEYMONSTER_*` environment variables.
    static func runProviderScript(
        _ script: String,
        match: ProviderTarget,
        actionKey: Character? = nil,
        actionLabel: String? = nil,
        in app: NSRunningApplication? = nil
    ) {
        var environment: [String: String] = [
            "KEYMONSTER_MATCH": match.value,
            "KEYMONSTER_PROVIDER_KIND": match.kind
        ]
        if let cwd = match.cwd { environment["KEYMONSTER_CWD"] = cwd }
        if let actionKey { environment["KEYMONSTER_ACTION_KEY"] = String(actionKey) }
        if let actionLabel { environment["KEYMONSTER_ACTION_LABEL"] = actionLabel }
        if let app, let socket = KittySocket.discover(pid: app.processIdentifier) {
            environment["KEYMONSTER_KITTY_SOCKET"] = socket
        }
        ScriptRunner().run(ScriptShortcut(path: script), arguments: [match.value], environment: environment)
    }

    /// Opens `url` through kitty, falling back to the system's default handler
    /// when kitty's remote control isn't there to ask.
    static func open(_ url: String, in app: NSRunningApplication) {
        let pid = app.processIdentifier
        let bundleURL = app.bundleURL
        Task.detached(priority: .userInitiated) {
            if let run = KittyRemote.runner(pid: pid, bundleURL: bundleURL),
               KittyRemote.openLink(url, run: run) { return }
            await MainActor.run {
                if let target = URL(string: url) { NSWorkspace.shared.open(target) }
            }
        }
    }

    /// Kitty exposes its window content as a single `AXTextArea` the size of the
    /// grid; that frame divided by the cell counts is the cell size.
    private static func textAreaFrame(of app: NSRunningApplication) -> CGRect? {
        guard let axApp = AXClient.application(app),
              let window = AXClient.focusedWindow(of: axApp) else { return nil }
        let children = AXClient.attributes(of: window, [kAXChildrenAttribute as String])
        for child in AXClient.elements(from: children[0]) {
            let values = AXClient.attributes(of: child, [kAXRoleAttribute as String])
            if values[0] as? String == "AXTextArea" { return AXClient.frame(of: child) }
        }
        return AXClient.frame(of: window)
    }
}
