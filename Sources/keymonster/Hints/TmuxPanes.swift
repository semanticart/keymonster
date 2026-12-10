import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints.tmux")

/// Where tmux put its panes, so scroll mode can aim wheel events at the
/// active one. Kitty shows a tmux window as one opaque text area; wheel events
/// land on whichever pane is under the pointer, so the pointer has to go to
/// the pane's cells rather than the middle of the whole grid.
enum TmuxPanes {
    /// A pane's place in the tmux window, in cells.
    struct Pane: Equatable {
        let left: Int
        let top: Int
        let width: Int
        let height: Int
        let isActive: Bool
        /// The window is zoomed on some pane, hiding the rest.
        var windowZoomed = false
        /// tmux's `%n` name for the pane, for sending it keys.
        var id = ""
        /// Rows a status bar at the top of the screen pushes the window down by.
        var rowOffset = 0
    }

    /// The `-F` format `parse` reads.
    static let format = "#{pane_active} #{pane_left} #{pane_top} #{pane_width} #{pane_height} "
        + "#{window_zoomed_flag} #{pane_id} #{status-position} #{status}"

    static func parse(_ output: String) -> [Pane] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ").map(String.init)
            let numbers = fields.prefix(6).compactMap { Int($0) }
            guard fields.count >= 6, numbers.count == 6, numbers[3] > 0, numbers[4] > 0 else { return nil }
            var pane = Pane(left: numbers[1], top: numbers[2], width: numbers[3], height: numbers[4],
                            isActive: numbers[0] == 1, windowZoomed: numbers[5] == 1)
            if fields.count == 9 {
                pane.id = fields[6]
                // `status` is off, on, or a line count from 2 to 5.
                let statusLines = fields[8] == "on" ? 1 : Int(fields[8]) ?? 0
                pane.rowOffset = fields[7] == "top" ? statusLines : 0
            }
            return pane
        }
    }

    /// The panes on screen: a zoomed window shows only its active one.
    static func visible(_ panes: [Pane]) -> [Pane] {
        panes.contains(where: \.windowZoomed) ? panes.filter(\.isActive) : panes
    }

    /// The panes' rects on screen, given the kitty text area they are drawn
    /// in, active pane first.
    static func frames(of panes: [Pane], in grid: TerminalGrid) -> [CGRect] {
        let cellWidth = grid.frame.width / CGFloat(max(grid.columns, 1))
        let cellHeight = grid.frame.height / CGFloat(max(grid.lines, 1))
        let shown = visible(panes)
        return (shown.filter(\.isActive) + shown.filter { !$0.isActive }).map { pane in
            CGRect(
                x: grid.frame.minX + CGFloat(pane.left) * cellWidth,
                y: grid.frame.minY + CGFloat(pane.top + pane.rowOffset) * cellHeight,
                width: CGFloat(pane.width) * cellWidth,
                height: CGFloat(pane.height) * cellHeight
            )
        }
    }

    /// The tmux client among `pids` (the kitty window's foreground processes),
    /// from `tmux list-clients -F "#{client_pid} #{window_id}"` output, as the
    /// id of the window that client is looking at.
    static func window(forClientIn pids: [Int], clients: String) -> String? {
        for line in clients.split(separator: "\n") {
            let fields = line.split(separator: " ")
            if fields.count == 2, let pid = Int(fields[0]), pids.contains(pid) {
                return String(fields[1])
            }
        }
        return nil
    }

    /// Runs one tmux subcommand and returns its stdout, nil on failure.
    typealias Runner = (_ arguments: [String]) -> Data?

    /// The panes of the window shown by the tmux client among `pids` (a kitty
    /// window's foreground processes); nil when none of them is a tmux client,
    /// so callers fall back to treating the window as one pane.
    static func panes(foregroundPIDs pids: [Int], run: Runner) -> [Pane]? {
        guard let clients = run(["list-clients", "-F", "#{client_pid} #{window_id}"])
                .flatMap({ String(bytes: $0, encoding: .utf8) }),
              let window = window(forClientIn: pids, clients: clients),
              let listing = run(["list-panes", "-t", window, "-F", format])
                .flatMap({ String(bytes: $0, encoding: .utf8) }) else {
            return nil
        }
        let panes = parse(listing)
        return panes.isEmpty ? nil : panes
    }

    /// `panes` as rects on screen, active first.
    static func frames(foregroundPIDs pids: [Int], grid: TerminalGrid, run: Runner) -> [CGRect]? {
        panes(foregroundPIDs: pids, run: run).map { frames(of: $0, in: grid) }
    }

    private static let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]

    static func executableURL() -> URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// A runner for the tmux binary, or nil when none is installed in a usual place.
    static func runner(timeout: TimeInterval = 1) -> Runner? {
        guard let url = executableURL() else { return nil }
        return { KittyRemote.execute(url, $0, timeout: timeout) }
    }
}

/// Splits scroll mode's one kitty pane into the tmux panes inside it.
enum KittyTmuxScroll {
    @MainActor
    static func framesAsync(in app: NSRunningApplication, textArea: CGRect) async -> [CGRect]? {
        guard app.bundleIdentifier == KittyRemote.bundleID else { return nil }
        let pid = app.processIdentifier
        let bundleURL = app.bundleURL
        let executableURL = app.executableURL
        let scale = KittyPadding.backingScale(at: textArea)
        return await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            return frames(
                pid: pid,
                bundleURL: bundleURL,
                executableURL: executableURL,
                textArea: textArea,
                backingScale: scale
            )
        }.value
    }

    /// The tmux panes' frames (active first) inside the kitty window, or nil
    /// when kitty isn't running tmux there (or can't be asked).
    static func frames(
        pid: pid_t,
        bundleURL: URL?,
        executableURL: URL?,
        textArea: CGRect,
        backingScale: CGFloat?
    ) -> [CGRect]? {
        guard let kitty = KittyRemote.runner(pid: pid, bundleURL: bundleURL),
              let listing = kitty(["ls"]),
              let window = KittyRemote.focusedWindowInfo(inLS: listing),
              !window.foregroundPIDs.isEmpty,
              let tmux = TmuxPanes.runner(),
              let panes = TmuxPanes.panes(foregroundPIDs: window.foregroundPIDs, run: tmux) else {
            return nil
        }
        let slotFrame = KittyLayout.slotFrame(of: window.normalizedRect, in: textArea)
        let padding = KittyPadding.of(
            pid: pid,
            executableURL: executableURL,
            frame: slotFrame,
            foregroundPIDs: window.ttyPIDs,
            backingScale: backingScale
        )
        let grid = TerminalGrid(frame: padding.inset(slotFrame), columns: window.columns, lines: window.lines)
        let frames = TmuxPanes.frames(of: panes, in: grid)
        log.debug("tmux panes: \(frames.count)")
        return frames
    }
}
