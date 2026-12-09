import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "hints")

/// Vimium-style click hints: pressing a hint shortcut overlays short labels on
/// everything clickable in the frontmost window (native controls and web
/// content alike); typing a label clicks it.
///
/// Targets too close together to label individually share one green area
/// label; typing it zooms into that area, where each target gets a normal
/// label. Backspace steps back out of the zoom.
///
/// The shortcut's mode picks the button, and holding Shift on the final letter
/// clicks with the opposite one. Escape, a real click, or any non-hint
/// keystroke dismisses the overlay.
///
/// All label/zoom rules live in `LabelSession`; this controller only scans
/// targets, feeds keystrokes in, and turns the resulting effects into overlay
/// updates and clicks.
@MainActor
final class HintModeController {
    fileprivate struct PendingIntent {
        let target: HintTarget
        let label: String
        let intents: [HintIntent]
    }

    /// Everything one activation owns; nil while the mode is inactive, so
    /// dismissal is a single assignment.
    fileprivate struct Session {
        let button: MouseClicker.Button
        let targets: [HintTarget]
        /// The app that was frontmost, for terminal links it must open.
        let app: NSRunningApplication?
        var labels: LabelSession
        var pendingIntent: PendingIntent?
    }

    private let deps: Dependencies
    private var overlay: any HintOverlayPresenting { deps.overlay }
    private var keyInput: any HintKeyCapturing { deps.keyInput }
    private var session: Session?
    private var noticeTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var pendingButton: MouseClicker.Button?
    private var activationGeneration = 0

    var isActive: Bool { session != nil || scanTask != nil || noticeTask != nil }

    private var filePathScript: String { deps.filePathScript() }

    init(dependencies: Dependencies = Dependencies()) {
        self.deps = dependencies
        keyInput.classifier.acceptsControl = true
        keyInput.handler = { [weak self] key in self?.handle(key) }
    }

    /// Fired by the global hotkeys. Pressing the active mode's shortcut again
    /// dismisses; pressing the other mode's shortcut switches button.
    func toggle(button: MouseClicker.Button) {
        if let pending = pendingButton, scanTask != nil {
            let switching = button != pending
            dismiss()
            guard switching else { return }
        } else if let session {
            let switching = button != session.button
            dismiss()
            guard switching else { return }
        }
        activate(button: button)
    }

    private func activate(button: MouseClicker.Button) {
        guard deps.isTrusted() else { deps.requestAccess(); return }
        // Terminals draw their text themselves, so the AX scan finds none of
        // its links; kitty's are read from its screen text instead.
        scanTask?.cancel()
        noticeTask?.cancel()
        noticeTask = nil
        overlay.hide()
        activationGeneration &+= 1
        let gen = activationGeneration
        pendingButton = button
        let frontmost = deps.frontmostApp()
        let findFiles = !filePathScript.isEmpty
        let scanAX = deps.scanAX
        let scanTerminal = deps.scanTerminal

        scanTask = Task { @MainActor [weak self] in
            async let axScan = scanAX()
            async let terminalScan = scanTerminal(frontmost, findFiles)
            let (scan, terminal) = await (axScan, terminalScan)
            guard let self, !Task.isCancelled, self.activationGeneration == gen else { return }
            self.scanTask = nil
            self.pendingButton = nil
            self.finishActivation(
                button: button, frontmost: frontmost, scan: scan, terminal: terminal
            )
        }
    }

    private func finishActivation(
        button: MouseClicker.Button,
        frontmost: NSRunningApplication?,
        scan: AXHintTargetFinder.Scan?,
        terminal: KittyLinkScanner.Outcome
    ) {
        if let frontmost,
           deps.frontmostApp()?.processIdentifier != frontmost.processIdentifier {
            log.debug("hint scan dropped: frontmost app changed")
            return
        }
        let found = (scan?.targets ?? []) + terminal.targets
        guard let windowFrame = scan?.windowFrame, !found.isEmpty else {
            log.info("no hint targets in the frontmost window")
            deps.beep()
            if let issue = terminal.issue, let frame = scan?.windowFrame {
                flashNotice("Kitty link hints: \(issue.detail)", over: frame)
            }
            return
        }
        guard keyInput.start() else {
            log.error("could not take key focus for hint input")
            deps.beep()
            return
        }

        // More targets than two-letter labels exist: drop the overflow.
        let targets = Array(found.prefix(HintLabels.maxCount))
        // Badges may go anywhere on the window's screen, so labels for
        // elements at the window's edge hang just outside it instead of
        // crowding (and clustering) within.
        let labels = LabelSession(
            anchors: targets.map(\.frame),
            windowFrame: windowFrame,
            screenBounds: deps.screenBounds(windowFrame),
            badgeSize: BadgeMetrics.size(forLabelLength:),
            alignment: deps.centerSmallHints() ? .adaptive : .leading
        )
        session = Session(button: button, targets: targets, app: frontmost, labels: labels)
        let groupHasIntents = labels.groups.map { group in
            group.members.contains { !HintIntents.forTarget(targets[$0]).isEmpty }
        }
        // Hints may still exist (a titlebar's buttons) when kitty's links
        // couldn't be read; say so rather than letting them look like all there is.
        overlay.show(
            groups: labels.groups, labels: labels.groupLabels, hasIntents: groupHasIntents,
            windowFrame: windowFrame,
            banner: terminal.issue.map { "Kitty link hints: \($0.detail)" }
        )
        overlay.setControlHeld(deps.isControlHeld())
        log.debug(
            "hint mode active with \(targets.count) targets in \(labels.groups.count) groups"
        )
        logClusters()
    }

    /// Dumps every cluster's area and member frames, for chasing layout
    /// surprises like a wash far wider than the targets it stands for.
    private func logClusters() {
        guard let session else { return }
        for (group, label) in zip(session.labels.groups, session.labels.groupLabels)
        where group.isCluster {
            let members: String = group.members.map { (memberIndex: Int) -> String in
                let target = session.targets[memberIndex]
                let frame = target.frame
                let desc = "(\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)))"
                return "\(target.role ?? "?") \(desc)"
            }.joined(separator: ", ")
            let area = group.area
            let areaDesc = "(\(Int(area.minX)),\(Int(area.minY)) \(Int(area.width))x\(Int(area.height)))"
            log.debug(
                """
                cluster \(label.uppercased(), privacy: .public): \
                area \(areaDesc, privacy: .public) members [\(members, privacy: .public)]
                """
            )
        }
    }

    private func handle(_ key: HintKeyEvent) {
        guard session != nil else { return }
        switch key {
        case .escape, .cancel:
            dismiss()
        case .enter:
            // Hint mode leaves the tap's `acceptsEnter` off, so Return never
            // arrives here; dismissing is the sane fallback if it somehow does.
            dismiss()
        case .controlChanged(let held):
            if session?.pendingIntent == nil {
                overlay.setControlHeld(held)
            }
        case .backspace:
            if session?.pendingIntent != nil {
                session?.pendingIntent = nil
                overlay.hideIntentPopover()
                overlay.setControlHeld(deps.isControlHeld())
            } else {
                apply(session?.labels.backspace())
            }
        case .letter(let letter, let shifted, let control):
            if let pending = session?.pendingIntent {
                guard let intent = pending.intents.first(where: { $0.key == letter }),
                      let session else {
                    deps.beep()
                    return
                }
                execute(intent, in: session)
            } else {
                apply(session?.labels.type(letter, shifted: shifted, control: control))
            }
        }
    }

    private func apply(_ effect: LabelSession.Effect?) {
        guard let effect else { return }
        switch effect {
        case .commit(let index, let shifted, let control):
            guard let session else { return }
            let target = session.targets[index]
            if control {
                openIntentPopover(for: target, targetIndex: index, in: session)
                return
            }
            commitDefault(target: target, targetIndex: index, shifted: shifted, in: session)
        case .unwound:
            break // nothing typed and no zoom: backspace has nothing to undo
        case .zoomIn(let area, let memberFrames, let labels):
            // Zoom magnifies a screenshot; without Screen Recording there is
            // nothing meaningful to show, so drop the mode and let the prompt
            // (or Settings alert) take over.
            guard deps.ensureScreenAccess() else {
                dismiss()
                return
            }
            let memberHasIntents: [Bool] = session?.labels.zoomed?.members.map { (memberIndex: Int) -> Bool in
                guard let session else { return false }
                return !HintIntents.forTarget(session.targets[memberIndex]).isEmpty
            } ?? []
            overlay.zoomIn(
                area: area, memberFrames: memberFrames, labels: labels, hasIntents: memberHasIntents
            )
        default:
            overlay.apply(effect)
        }
    }

    /// Says why nothing was hinted, for a few seconds, over the window. For
    /// failures the user can fix (a terminal that isn't set up), where a bare
    /// beep would leave them guessing.
    private func flashNotice(_ text: String, over windowFrame: CGRect) {
        overlay.showBanner(text, windowFrame: windowFrame)
        let duration = deps.noticeDuration
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.session == nil else { return }
            self.overlay.hide()
        }
    }

    func dismiss() {
        activationGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        pendingButton = nil
        noticeTask?.cancel()
        noticeTask = nil
        keyInput.stop()
        overlay.hide()
        session = nil
    }
}

private extension HintModeController {
    func commitDefault(
        target: HintTarget,
        targetIndex: Int,
        shifted: Bool,
        in session: Session
    ) {
        if let provider = target.provider {
            if let defaultAction = provider.defaultAction {
                dismiss()
                runProviderAction(
                    defaultAction, match: provider, actionKey: nil, actionLabel: nil, in: session
                )
            } else {
                openIntentPopover(for: target, targetIndex: targetIndex, in: session)
            }
            return
        }
        let button = shifted ? session.button.opposite : session.button
        dismiss()
        if let bang = target.bang, let app = session.app {
            deps.typeBang(bang, app)
        } else if let file = target.file {
            deps.openFile(file, filePathScript, nil, session.app)
        } else if let url = target.linkURL, let app = session.app {
            deps.openURL(url, app)
        } else {
            deps.click(target.clickPoint, button)
        }
    }

    func openIntentPopover(for target: HintTarget, targetIndex: Int, in session: Session) {
        let intents = HintIntents.forTarget(target)
        guard !intents.isEmpty else {
            deps.beep()
            return
        }
        let displayLabel = label(forTargetIndex: targetIndex, in: session.labels)
        self.session?.pendingIntent = PendingIntent(
            target: target, label: displayLabel, intents: intents
        )
        let header = HintIntents.header(for: target)
        overlay.setControlHeld(false)
        overlay.showIntentPopover(
            target: target.frame,
            kindLabel: header.kindLabel,
            targetSummary: header.summary,
            targetLabel: displayLabel,
            intents: intents
        )
    }

    func label(forTargetIndex targetIndex: Int, in labels: LabelSession) -> String {
        if let zoomed = labels.zoomed, let pos = zoomed.members.firstIndex(of: targetIndex) {
            let zoomLabels = HintLabels.labels(count: zoomed.members.count)
            if pos < zoomLabels.count { return zoomLabels[pos] }
        }
        if let groupIndex = labels.groups.firstIndex(where: { $0.members.contains(targetIndex) }),
           groupIndex < labels.groupLabels.count {
            return labels.groupLabels[groupIndex]
        }
        return ""
    }

    func execute(_ intent: HintIntent, in session: Session) {
        dismiss()
        switch intent.action {
        case .copyURL(let url):
            deps.copyToClipboard(url)
        case .openFile(let file, let intentName):
            deps.openFile(file, filePathScript, intentName, session.app)
        case .runProviderAction(let target, let match):
            runProviderAction(
                target, match: match, actionKey: intent.key, actionLabel: intent.title, in: session
            )
        }
    }

    func runProviderAction(
        _ target: ProviderAction.Target,
        match: ProviderTarget,
        actionKey: Character?,
        actionLabel: String?,
        in session: Session
    ) {
        switch target {
        case .copy(let text):
            deps.copyToClipboard(text)
        case .url(let url):
            if let app = session.app {
                deps.openURL(url, app)
            } else {
                deps.openExternalURL(url)
            }
        case .script(let script):
            deps.runProviderScript(script, match, actionKey, actionLabel, session.app)
        }
    }
}
