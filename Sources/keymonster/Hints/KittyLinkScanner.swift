import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints.kitty")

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
        let slotFrame = KittyLayout.slotFrame(of: screen.normalizedRect, in: frame)
        let padding = KittyPadding.of(
            pid: target.pid,
            executableURL: target.executableURL,
            frame: slotFrame,
            foregroundPIDs: screen.ttyPIDs,
            backingScale: target.backingScale
        )
        let grid = TerminalGrid(frame: padding.inset(slotFrame), columns: screen.columns, lines: screen.lines)
        var targets = grid.targets(for: links, windowID: screen.windowID)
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
        let suggestions = BangSuggestions.find(in: layout, regions: regions)
        guard panes == nil, let windowID = screen.windowID else { return suggestions }
        return suggestions.map { suggestion in
            BangSuggestion(
                target: BangTarget(
                    command: suggestion.target.command,
                    paneID: suggestion.target.paneID,
                    kittyWindowID: windowID
                ),
                span: suggestion.span
            )
        }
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
                    BangSuggestions.type(bang.command, windowID: bang.kittyWindowID, kitty: $0)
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

    /// Opens `url` directly in Google Chrome for `chrome://` links; otherwise
    /// opens through kitty, falling back to the system's default handler when
    /// kitty's remote control isn't there to ask.
    static func open(_ url: String, windowID: Int? = nil, in app: NSRunningApplication) {
        let pid = app.processIdentifier
        let bundleURL = app.bundleURL
        Task.detached(priority: .userInitiated) {
            routeOpen(
                url,
                windowID: windowID,
                openChrome: { target in
                    Task { @MainActor in openInChrome(target) }
                },
                openViaKitty: { link, winID in
                    guard let run = KittyRemote.runner(pid: pid, bundleURL: bundleURL) else { return false }
                    return KittyRemote.openLink(link, windowID: winID, run: run)
                },
                openDefault: { target in
                    Task { @MainActor in NSWorkspace.shared.open(target) }
                }
            )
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

extension KittyLinkScanner {
    nonisolated static let chromeBundleIDs = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary"
    ]

    nonisolated static func isChromeURL(_ url: String) -> Bool {
        URL(string: url)?.scheme?.lowercased() == "chrome"
    }

    nonisolated static func chromeApplicationURL(
        runningBundleURLs: [String: URL],
        installedURL: (String) -> URL?
    ) -> URL? {
        for bundleID in chromeBundleIDs {
            if let running = runningBundleURLs[bundleID] { return running }
        }
        for bundleID in chromeBundleIDs {
            if let installed = installedURL(bundleID) { return installed }
        }
        return nil
    }

    private static func chromeApplicationURL() -> URL? {
        var running: [String: URL] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier,
                  let bundleURL = app.bundleURL,
                  running[bundleID] == nil else { continue }
            running[bundleID] = bundleURL
        }
        return chromeApplicationURL(
            runningBundleURLs: running,
            installedURL: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        )
    }

    nonisolated static func routeOpen(
        _ url: String,
        windowID: Int? = nil,
        openChrome: (URL) -> Void,
        openViaKitty: (String, Int?) -> Bool,
        openDefault: (URL) -> Void
    ) {
        if isChromeURL(url) {
            if let target = URL(string: url) { openChrome(target) }
            return
        }
        if openViaKitty(url, windowID) { return }
        if let target = URL(string: url) { openDefault(target) }
    }

    static func openInChrome(_ url: String) {
        guard let target = URL(string: url) else {
            log.error("invalid chrome URL: \(url, privacy: .public)")
            NSSound.beep()
            return
        }
        openInChrome(target)
    }

    static func openInChrome(_ target: URL) {
        guard let chromeAppURL = chromeApplicationURL() else {
            log.error("Google Chrome not found to open \(target.absoluteString, privacy: .public)")
            NSSound.beep()
            return
        }
        Task { @MainActor in
            do {
                _ = try await NSWorkspace.shared.open(
                    [target],
                    withApplicationAt: chromeAppURL,
                    configuration: NSWorkspace.OpenConfiguration()
                )
            } catch {
                log.error(
                    "failed to open \(target.absoluteString, privacy: .public) in Chrome: \(error)"
                )
                NSSound.beep()
            }
        }
    }
}
