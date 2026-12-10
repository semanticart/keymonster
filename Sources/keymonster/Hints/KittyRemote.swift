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
        var windowID: Int?
        var processPID: Int?
        var normalizedRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)

        var ttyPIDs: [Int] {
            guard let processPID, !foregroundPIDs.contains(processPID) else { return foregroundPIDs }
            return foregroundPIDs + [processPID]
        }
    }

    struct WindowInfo: Equatable {
        var id: Int?
        let columns: Int
        let lines: Int
        let cwd: String?
        /// Pids of the processes in the window's foreground group — how a tmux
        /// client running in it is recognized.
        var foregroundPIDs: [Int] = []
        var processPID: Int?
        var normalizedRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)

        var ttyPIDs: [Int] {
            guard let processPID, !foregroundPIDs.contains(processPID) else { return foregroundPIDs }
            return foregroundPIDs + [processPID]
        }
    }

    /// Runs one `kitten @` subcommand against the right kitty and returns its
    /// stdout, or nil if it failed. Injectable so `screen(run:)` is testable.
    typealias Runner = (_ subcommand: [String]) -> Data?

    static func screen(run: Runner) -> Screen? {
        guard let listing = run(["ls"]), let info = focusedWindowInfo(inLS: listing) else {
            return nil
        }
        let match = info.id.map { "id:\($0)" } ?? "state:focused"
        guard let data = run(["get-text", "--match", match, "--ansi"]),
              let text = String(bytes: data, encoding: .utf8) else {
            return nil
        }
        return Screen(
            ansiText: text, columns: info.columns, lines: info.lines, cwd: info.cwd,
            foregroundPIDs: info.foregroundPIDs, windowID: info.id, processPID: info.processPID,
            normalizedRect: info.normalizedRect
        )
    }

    /// The primary window's size in cells, from `kitten @ ls` JSON.
    static func focusedWindowSize(inLS data: Data) -> (columns: Int, lines: Int)? {
        focusedWindowInfo(inLS: data).map { ($0.columns, $0.lines) }
    }

    /// `focusedWindowSize` plus the window's working directory, PIDs, and
    /// normalized slot rect inside `AXTextArea`. When the active tab has multiple
    /// windows in a supported layout, picks the largest visible window.
    static func focusedWindowInfo(inLS data: Data) -> WindowInfo? {
        guard let osWindows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return nil
        }
        for osWindow in osWindows where osWindow["is_focused"] as? Bool == true {
            let tabs = (osWindow["tabs"] as? [[String: Any]]) ?? []
            for tab in tabs where tab["is_active"] as? Bool == true {
                guard let placed = KittyLayout.primaryWindow(inTab: tab) else {
                    let count = (tab["windows"] as? [[String: Any]])?.count ?? 0
                    if count > 1 {
                        log.info("kitty tab has \(count) windows in an unsupported layout; skipping link hints")
                    }
                    return nil
                }
                return WindowInfo(
                    id: placed.id,
                    columns: placed.columns,
                    lines: placed.lines,
                    cwd: placed.cwd,
                    foregroundPIDs: placed.foregroundPIDs,
                    processPID: placed.processPID,
                    normalizedRect: placed.normalizedRect
                )
            }
        }
        return nil
    }

    /// Asks kitty to open `url` the way a click on it would — through its
    /// `open_url_with` and `open-actions.conf`, so e.g. file links still land in
    /// the user's editor overlay. False if kitty couldn't be reached.
    static func openLink(_ url: String, windowID: Int? = nil, run: Runner) -> Bool {
        if let windowID {
            return run(["action", "--match", "id:\(windowID)", "open_url", url]) != nil
        }
        return run(["action", "open_url", url]) != nil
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

    /// Whether any active tab has multiple windows in a layout keymonster
    /// cannot map back onto `AXTextArea`.
    static func hasUnsupportedActiveTabLayout(inLS data: Data) -> Bool {
        guard let osWindows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return false
        }
        for osWindow in osWindows {
            for tab in (osWindow["tabs"] as? [[String: Any]]) ?? [] where tab["is_active"] as? Bool == true {
                let count = (tab["windows"] as? [[String: Any]])?.count ?? 0
                if count > 1 && KittyLayout.primaryWindow(inTab: tab) == nil {
                    return true
                }
            }
        }
        return false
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
