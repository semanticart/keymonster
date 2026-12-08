import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "scroll")

/// Keyboard-driven scrolling. A hotkey outlines every scrollable pane in the
/// frontmost window with a letter badge; typing a pane's letter activates it,
/// and j/k then scroll it line by line (hold for key repeat). A lone pane skips
/// the pick and scrolls immediately. The active pane keeps its outline, re-read
/// from the accessibility tree as scrolling proceeds so it tracks the pane if
/// it moves — and stands down if the pane disappears. Delete returns to the
/// pane pick; Escape, a real click, or any non-scroll keystroke dismisses.
@MainActor
final class ScrollModeController {
    /// Everything one activation owns; the pane list survives into scrolling so
    /// Delete can reopen the pick.
    private struct Session {
        var panes: [ScrollPane]
        let windowFrame: CGRect
        /// The browser page behind the panes, for the `!` shortcut.
        var pageURL: URL?
        /// Every pane found, before a per-site rule narrowed the list.
        var allPanes: [ScrollPane]
        /// The site whose always-biggest-pane rule chose the pane, if one did.
        var ruleHost: String?
    }

    private enum Phase {
        case inactive
        /// Badged panes are on screen, waiting for a letter.
        case selecting(Session, HintSelection)
        /// `index` names the pane in the session that j/k drive.
        case scrolling(Session, index: Int)
    }

    private let overlay = HintOverlay()
    private let keyInput = HintKeyPanel()
    private let scroller = SmoothScroller()
    private var phase: Phase = .inactive
    private var scanTask: Task<Void, Never>?
    private var activationGeneration = 0
    private var lastOutlineRefresh: Date = .distantPast
    private let outlineRefreshInterval: TimeInterval = 0.2

    var isActive: Bool {
        if scanTask != nil { return true }
        if case .inactive = phase { return false }
        return true
    }

    private let settings: AppSettings

    init(settings: AppSettings = .shared) {
        self.settings = settings
        // `!` remembers the site; the classifier must let it through.
        keyInput.classifier.extraCharacters = ["!"]
        keyInput.handler = { [weak self] key in self?.handle(key) }
    }

    /// Fired by the global hotkey; pressing it again dismisses.
    func toggle() {
        if isActive {
            dismiss()
        } else {
            activate()
        }
    }

    private func activate() {
        guard Paster.isTrusted else { Paster.requestAccess(); return }
        scanTask?.cancel()
        activationGeneration &+= 1
        let gen = activationGeneration
        let frontmost = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmost?.processIdentifier

        scanTask = Task { @MainActor [weak self] in
            guard let scan = await AXScrollPaneFinder.scanAsync() else {
                guard let self, !Task.isCancelled, self.activationGeneration == gen else { return }
                self.scanTask = nil
                NSSound.beep()
                return
            }
            guard let self, !Task.isCancelled, self.activationGeneration == gen else { return }
            let all = await self.tmuxAimed(scan.panes, windowFrame: scan.windowFrame, frontmost: frontmost)
            guard !Task.isCancelled, self.activationGeneration == gen else { return }
            self.scanTask = nil
            if let frontmostPID,
               NSWorkspace.shared.frontmostApplication?.processIdentifier != frontmostPID {
                log.debug("scroll scan dropped: frontmost app changed")
                return
            }
            self.finishActivation(scan: scan, all: all)
        }
    }

    private func finishActivation(scan: AXScrollPaneFinder.Scan, all: [ScrollPane]) {
        let panes = ScrollDomainRule.resolve(
            panes: all, pageURL: scan.pageURL,
            rules: settings.largestScrollDomains, windowFrame: scan.windowFrame
        )
        let session = Session(
            panes: panes, windowFrame: scan.windowFrame, pageURL: scan.pageURL, allPanes: all,
            ruleHost: panes.count < all.count ? ScrollDomainRule.rule(for: scan.pageURL) : nil
        )
        switch ScrollActivation.forPaneCount(session.panes.count) {
        case .none:
            log.info("no scrollable panes in the frontmost window")
            NSSound.beep()
        case .scroll(let index):
            guard keyInput.start() else { return captureFailed() }
            startScrolling(session, index: index)
        case .select:
            guard keyInput.start() else { return captureFailed() }
            startSelecting(session)
        }
    }

    /// Kitty running tmux shows every tmux pane inside one text area, and
    /// wheel events go to whatever is under the pointer — so split that area
    /// into the tmux panes, active first, and let the usual pick aim at one.
    /// Tmux then hands the wheel to the program in it (or its own copy-mode,
    /// per the user's bindings); we only aim.
    private func tmuxAimed(
        _ panes: [ScrollPane], windowFrame: CGRect, frontmost: NSRunningApplication?
    ) async -> [ScrollPane] {
        guard let app = frontmost,
              app.bundleIdentifier == KittyRemote.bundleID,
              panes.count == 1, let pane = panes.first,
              let frames = await KittyTmuxScroll.framesAsync(in: app, textArea: pane.frame) else {
            return panes
        }
        let usable = frames.filter {
            let visible = $0.intersection(windowFrame)
            return !visible.isNull && visible.width >= 8 && visible.height >= 8
        }
        guard !usable.isEmpty else { return panes }
        return usable.map { frame in
            var split = pane
            split.frame = frame
            split.tracksElement = false
            return split
        }
    }

    private func captureFailed() {
        log.error("could not take key focus for scroll input")
        NSSound.beep()
    }

    private func startSelecting(_ session: Session) {
        scroller.cancel()
        let labels = HintLabels.labels(count: session.panes.count)
        phase = .selecting(session, HintSelection(labels: labels))
        overlay.showPanes(
            zip(session.panes, labels).map { (rect: visibleRect(of: $0, in: session), label: $1) },
            windowFrame: session.windowFrame
        )
        log.debug("scroll mode picking among \(session.panes.count) panes")
    }

    private func startScrolling(_ session: Session, index: Int) {
        lastOutlineRefresh = .distantPast
        phase = .scrolling(session, index: index)
        showActivePane(session, index: index)
        log.debug("scrolling pane \(index) of \(session.panes.count)")
    }

    private func showActivePane(_ session: Session, index: Int) {
        var banner = "J/K to scroll (⇧ faster) · Esc to stop"
        if let host = session.ruleHost { banner += " · biggest pane on \(host)" }
        overlay.showPanes(
            [(rect: visibleRect(of: session.panes[index], in: session), label: nil)],
            windowFrame: session.windowFrame,
            banner: banner
        )
    }

    /// Badges, outlines, and the scroll point all aim at the part of the pane
    /// actually on the window, not the full extent of a pane that hangs off it.
    private func visibleRect(of pane: ScrollPane, in session: Session) -> CGRect {
        pane.frame.intersection(session.windowFrame)
    }

    private func handle(_ key: HintKeyEvent) {
        switch phase {
        case .inactive:
            break
        case .selecting(let session, let selection):
            handlePick(key, session: session, selection: selection)
        case .scrolling(let session, let index):
            handleScroll(key, session: session, index: index)
        }
    }

    private func handlePick(_ key: HintKeyEvent, session: Session, selection: HintSelection) {
        var selection = selection
        switch key {
        case .escape, .cancel, .enter:
            dismiss()
        case .backspace:
            selection.backspace()
            phase = .selecting(session, selection)
            overlay.update(typed: selection.typed)
        case .letter("!", _):
            rememberSite(session)
        case .letter(let letter, _):
            switch selection.type(letter) {
            case .matched(let index):
                startScrolling(session, index: index)
            case .pending:
                phase = .selecting(session, selection)
                overlay.update(typed: selection.typed)
            case .rejected:
                NSSound.beep()
            }
        }
    }

    private func handleScroll(_ key: HintKeyEvent, session: Session, index: Int) {
        switch key {
        case .escape, .cancel, .enter:
            dismiss()
        case .backspace:
            // Back to the pick — unless it was skipped for being a lone pane,
            // in which case there's nothing to go back to.
            if session.panes.count > 1 {
                startSelecting(session)
            }
        case .letter("!", _):
            rememberSite(session)
        case .letter(let letter, let shifted):
            guard let pixels = ScrollWheel.pixels(for: letter, shifted: shifted) else {
                NSSound.beep()
                return
            }
            let rect = visibleRect(of: session.panes[index], in: session)
            guard !rect.isNull, !rect.isEmpty else {
                dismiss()
                return
            }
            scroller.scroll(pixels: pixels, at: CGPoint(x: rect.midX, y: rect.midY))
            let now = Date()
            if now.timeIntervalSince(lastOutlineRefresh) >= outlineRefreshInterval {
                refreshOutline(session, index: index, now: now)
            }
        }
    }

    /// `!`: always scroll the biggest pane on this page's site from now on.
    /// Takes effect immediately — the pick collapses to that pane.
    private func rememberSite(_ session: Session) {
        guard let host = ScrollDomainRule.rule(for: session.pageURL),
              let biggest = ScrollDomainRule.largest(of: session.allPanes, in: session.windowFrame) else {
            NSSound.beep()
            return
        }
        scroller.cancel()
        if !settings.largestScrollDomains.contains(host) {
            settings.largestScrollDomains.append(host)
        }
        var narrowed = session
        narrowed.panes = [biggest]
        narrowed.ruleHost = host
        startScrolling(narrowed, index: 0)
    }

    /// Keeps the outline honest while scrolling: panes rarely move, but ones
    /// that do (a collapsing sidebar, a closing sheet) drag their outline
    /// along, and a pane that vanished ends the mode instead of scrolling
    /// blind.
    private func refreshOutline(_ session: Session, index: Int, now: Date) {
        lastOutlineRefresh = now
        var session = session
        guard let frame = AXScrollPaneFinder.currentFrame(of: session.panes[index]),
              ScrollPaneFilter.isUsable(visible: frame.intersection(session.windowFrame)) else {
            dismiss()
            return
        }
        guard frame != session.panes[index].frame else { return }
        session.panes[index].frame = frame
        phase = .scrolling(session, index: index)
        showActivePane(session, index: index)
    }

    func dismiss() {
        activationGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        scroller.cancel()
        lastOutlineRefresh = .distantPast
        keyInput.stop()
        overlay.hide()
        phase = .inactive
    }
}
