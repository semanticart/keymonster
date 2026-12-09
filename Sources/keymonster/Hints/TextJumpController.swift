import AppKit
import ApplicationServices
import os.log

private let log = Logger(subsystem: "keymonster", category: "textjump")

/// Keyboard-driven caret placement inside the focused text field (native or
/// web). A hotkey arms the mode; the next key names a target character, every
/// on-screen occurrence of it gets a short label, and typing a label drops the
/// caret just before that character. A lone occurrence skips the label and
/// takes the caret immediately.
///
/// Occurrences too close together to label individually share one green area
/// label; typing it zooms into that area, where each occurrence gets a normal
/// label. Delete backs out of the zoom, then out of the labels to pick a
/// different character; Escape, a real click, or any non-hint keystroke
/// dismisses.
///
/// All label/zoom rules live in `LabelSession`; this controller only reads the
/// field, feeds keystrokes in, and turns the resulting effects into overlay
/// updates and caret moves.
@MainActor
final class TextJumpController {
    /// The focused field captured when the mode armed.
    private struct Field {
        let element: AXUIElement
        let value: String
        let windowFrame: CGRect
    }

    /// The mode's whole life as one value: transitions are single assignments,
    /// and a phase can't carry stale leftovers from another.
    private enum Phase {
        case inactive
        /// Waiting for the keystroke that names the target character.
        case armed(Field)
        /// Labels are on screen; `hits` are what `labels` commits index into.
        case labeling(Field, hits: [TextOccurrence], labels: LabelSession)
    }

    /// What a target character's matches call for. Split out of `showLabels` so
    /// the rules are testable without a live accessibility tree.
    enum Outcome: Equatable {
        /// Nothing visible matched; stay armed so another character can be tried.
        case noMatch
        /// A lone match has nothing to disambiguate, so take the caret straight there.
        case jump(TextCaret)
        /// Several matches; label them and wait for a pick.
        case label
    }

    static func outcome(for occurrences: [TextOccurrence]) -> Outcome {
        switch occurrences.count {
        case 0: return .noMatch
        case 1: return .jump(occurrences[0].caret)
        default: return .label
        }
    }

    private let deps: Dependencies
    private var overlay: any HintOverlayPresenting { deps.overlay }
    private var keyInput: any HintKeyCapturing { deps.keyInput }
    private var phase: Phase = .inactive

    var isActive: Bool {
        if case .inactive = phase { return false }
        return true
    }

    init(dependencies: Dependencies = Dependencies()) {
        self.deps = dependencies
        // The target character can be anything typed — a digit, punctuation, or
        // a space — not just a hint letter, so take keystrokes raw.
        keyInput.classifier.reportsRawCharacters = true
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
        guard deps.isTrusted() else { deps.requestAccess(); return }
        guard let focus = deps.focusedText() else {
            log.info("no focused text field to jump in")
            deps.beep()
            return
        }
        guard let windowFrame = deps.focusedWindowFrame(), !windowFrame.isEmpty else {
            log.info("no focused window for text jump")
            deps.beep()
            return
        }
        guard keyInput.start() else {
            log.error("could not take key focus for text jump input")
            deps.beep()
            return
        }
        log.debug("text jump armed over the focused field")

        let field = Field(element: focus.element, value: focus.value, windowFrame: windowFrame)
        keyInput.classifier.reportsRawCharacters = true
        phase = .armed(field)
        // Confirm the mode is armed and prompt for the target character; the
        // labels replace this banner once a character is chosen.
        overlay.showBanner("Jump to a character…", windowFrame: windowFrame)
    }

    private func handle(_ key: HintKeyEvent) {
        switch phase {
        case .inactive:
            break
        case .armed(let field):
            handleCharacter(key, field: field)
        case .labeling(let field, let hits, let labels):
            handleLabel(key, field: field, hits: hits, labels: labels)
        }
    }

    /// First phase: the keystroke names the character to jump to.
    private func handleCharacter(_ key: HintKeyEvent, field: Field) {
        switch key {
        case .escape, .cancel, .enter:
            dismiss()
        case .backspace:
            break // nothing typed yet; ignore
        case .controlChanged:
            break
        case .letter(let character, _, _):
            showLabels(for: character, field: field)
        }
    }

    /// Second phase: the keystrokes spell a label — a group label first, then a
    /// member label if the group opened a zoom.
    private func handleLabel(
        _ key: HintKeyEvent, field: Field,
        hits: [TextOccurrence], labels: LabelSession
    ) {
        var labels = labels
        let effect: LabelSession.Effect
        switch key {
        case .escape, .cancel, .enter:
            dismiss()
            return
        case .backspace:
            effect = labels.backspace()
        case .controlChanged:
            return
        case .letter(let character, _, _):
            // Labels are lowercase letters; the raw keystroke may be shifted or
            // otherwise, so fold it before matching.
            guard let letter = String(character).lowercased().first else {
                dismiss()
                return
            }
            effect = labels.type(letter, shifted: false)
        }
        // Store the advanced session before acting on the effect: a commit
        // dismisses, and dismissal must win over this write-back.
        phase = .labeling(field, hits: hits, labels: labels)
        switch effect {
        case .commit(let index, _, _):
            placeCursor(to: hits[index].caret, element: field.element)
        case .unwound:
            backToCharacterPick(field)
        case .zoomIn:
            // Zoom magnifies a screenshot; without Screen Recording there is
            // nothing meaningful to show, so drop the mode and let the prompt
            // (or Settings alert) take over.
            guard deps.ensureScreenAccess() else {
                dismiss()
                return
            }
            overlay.apply(effect)
        default:
            overlay.apply(effect)
        }
    }

    private func showLabels(for character: Character, field: Field) {
        let occurrences = deps.occurrences(character, field.value, field.element, field.windowFrame)
        switch Self.outcome(for: occurrences) {
        case .noMatch:
            deps.beep()
            return
        case .jump(let caret):
            placeCursor(to: caret, element: field.element)
            return
        case .label:
            break
        }
        // Badges may go anywhere on the window's screen; see HintScreens. They
        // center on their glyph rather than hanging off its left edge — an
        // anchor here is a few points wide against an ~18pt badge, so a
        // left-aligned badge reads as pointing a character too far right.
        let labels = LabelSession(
            anchors: occurrences.map(\.rect),
            windowFrame: field.windowFrame,
            screenBounds: deps.screenBounds(field.windowFrame),
            badgeSize: BadgeMetrics.size(forLabelLength:),
            alignment: .centered
        )
        keyInput.classifier.reportsRawCharacters = false
        phase = .labeling(field, hits: occurrences, labels: labels)
        overlay.show(
            groups: labels.groups, labels: labels.groupLabels, windowFrame: field.windowFrame
        )
    }

    /// Drops the labels and returns to waiting for a target character, keeping
    /// the field session alive.
    private func backToCharacterPick(_ field: Field) {
        keyInput.classifier.reportsRawCharacters = true
        phase = .armed(field)
        overlay.showBanner("Jump to a character…", windowFrame: field.windowFrame)
    }

    private func placeCursor(to caret: TextCaret, element: AXUIElement) {
        dismiss()
        deps.setCursor(element, caret)
    }

    func dismiss() {
        keyInput.stop()
        keyInput.classifier.reportsRawCharacters = true
        overlay.hide()
        phase = .inactive
    }
}

extension TextJumpController {
    @MainActor
    struct Dependencies {
        var overlay: any HintOverlayPresenting = HintOverlay()
        var keyInput: any HintKeyCapturing = HintKeyPanel()
        var isTrusted: @MainActor () -> Bool = { Paster.isTrusted }
        var requestAccess: @MainActor () -> Void = { Paster.requestAccess() }
        var ensureScreenAccess: @MainActor () -> Bool = { WindowCapture.ensureAccess() }
        var focusedText: @MainActor () -> AXFocusedText.Focus? = { AXFocusedText.focused() }
        var focusedWindowFrame: @MainActor () -> CGRect? = {
            AXHintTargetFinder.focusedWindowFrame()
        }
        var occurrences: @MainActor (Character, String, AXUIElement, CGRect) -> [TextOccurrence] = {
            AXFocusedText.occurrences(of: $0, in: $1, element: $2, within: $3)
        }
        var setCursor: @MainActor (AXUIElement, TextCaret) -> Void = {
            AXFocusedText.setCursor($0, to: $1)
        }
        var screenBounds: @MainActor (CGRect) -> CGRect = { HintScreens.bounds(around: $0) }
        var beep: @MainActor () -> Void = { NSSound.beep() }
    }
}
