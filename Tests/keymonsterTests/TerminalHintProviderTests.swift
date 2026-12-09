import AppKit
import CoreGraphics
import XCTest

@testable import keymonster

final class TerminalHintProviderTests: XCTestCase {
    private let uuid1 = "123e4567-e89b-12d3-a456-426614174000"
    private let uuid2 = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

    func testTopLevelActionKeyLabelActorMatchesWrappedTextOnGrid() throws {
        let provider = try TerminalHintProvider(name: "uuid.js", source: """
        var actionKey = "o";
        var actionLabel = "Open UUID";
        var actor = "~/bin/open-uuid";

        function matcher(screen) {
          var re = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/ig;
          var out = [];
          var m;
          while ((m = re.exec(screen.text)) !== null) {
            out.push({ start: m.index, end: m.index + m[0].length, value: m[0] });
          }
          return out;
        }
        """)

        // uuid1 wraps across row 0 and row 1 in a 30-column terminal; uuid2 sits on row 2.
        let line1 = "id=\(uuid1)"
        let line2 = "next=\(uuid2)"
        let ansi = "\(line1)\n\(line2)"
        let layout = TerminalLinks.layout(inANSI: ansi, columns: 30)
        let found = provider.matches(in: layout, cwd: "/Users/ship/src")

        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].provider.kind, "UUID")
        XCTAssertEqual(found[0].provider.value, uuid1)
        XCTAssertEqual(found[0].provider.cwd, "/Users/ship/src")
        XCTAssertEqual(found[0].provider.actions, [
            ProviderAction(
                actionKey: "o",
                actionLabel: "Open UUID",
                subtitle: nil,
                target: .script("~/bin/open-uuid")
            )
        ])
        // Wrapped across 2 spans on rows 0 and 1.
        XCTAssertEqual(found[0].spans, [
            CellSpan(row: 0, startColumn: 3, endColumn: 30),
            CellSpan(row: 1, startColumn: 0, endColumn: 9)
        ])
        XCTAssertEqual(found[1].provider.value, uuid2)
    }

    func testValueFallbackAndMultiActionsWithDefaultAction() throws {
        let provider = try TerminalHintProvider(name: "ticket.js", source: """
        function matcher(screen) {
          if (screen.text.indexOf("ENG-192") === -1) return [];
          return [{
            kind: "LINEAR",
            value: "ENG-192",
            summary: "ENG-192 (issue)",
            defaultAction: { url: "https://linear.app/issue/ENG-192" },
            actions: [
              { actionKey: "y", actionLabel: "Copy ID", copy: true },
              { actionKey: "o", actionLabel: "Open Linear", url: "https://linear.app/issue/ENG-192" },
              { actionKey: "w", actionLabel: "Work on", subtitle: "tmux", actor: "~/bin/work-on" }
            ]
          }];
        }
        """)
        let layout = TerminalLinks.layout(inANSI: "fix ENG-192 and ENG-192", columns: 80)
        let found = provider.matches(in: layout, cwd: nil)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].provider.kind, "LINEAR")
        XCTAssertEqual(found[0].provider.summary, "ENG-192 (issue)")
        XCTAssertEqual(found[0].provider.defaultAction, .url("https://linear.app/issue/ENG-192"))
        XCTAssertEqual(found[0].provider.actions.map(\.actionKey), ["y", "o", "w"])
        XCTAssertEqual(found[0].provider.actions[0].target, .copy("ENG-192"))
        XCTAssertEqual(found[0].provider.actions[1].target, .url("https://linear.app/issue/ENG-192"))
        XCTAssertEqual(found[0].provider.actions[2].target, .script("~/bin/work-on"))
        XCTAssertEqual(found[0].spans, [CellSpan(row: 0, startColumn: 4, endColumn: 11)])
        XCTAssertEqual(found[1].spans, [CellSpan(row: 0, startColumn: 16, endColumn: 23)])
    }

    func testInvalidScriptsAndRuntimeErrorsAreHandledCleanly() throws {
        XCTAssertThrowsError(try TerminalHintProvider(name: "bad.js", source: "function ("))
        XCTAssertThrowsError(try TerminalHintProvider(name: "nomatch.js", source: "var actionKey = 'x';")) { err in
            XCTAssertEqual("\(err)", "does not define a matcher(screen) function")
        }

        let throwing = try TerminalHintProvider(
            name: "boom.js",
            source: "function matcher() {\n  throw new Error('oops');\n}"
        )
        let layout = TerminalLinks.layout(inANSI: "hello", columns: 80)
        XCTAssertTrue(throwing.matches(in: layout, cwd: nil).isEmpty)
        XCTAssertEqual(throwing.lastError, "Error: oops (line 2)")

        let nonArray = try TerminalHintProvider(
            name: "obj.js",
            source: "function matcher() { return { value: 'hello' }; }"
        )
        XCTAssertTrue(nonArray.matches(in: layout, cwd: nil).isEmpty)
        XCTAssertEqual(nonArray.lastError, "matcher must return an array")
    }

    func testStoreLoadsSortedScriptsSkipsBrokenAndCaches() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("keymonster-hint-providers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try "var actionKey='o'; var actionLabel='B'; var actor='~/b'; function matcher(s){return [{value:'foo'}]}"
            .write(to: dir.appendingPathComponent("b.js"), atomically: true, encoding: .utf8)
        try "function matcher(){return []}"
            .write(to: dir.appendingPathComponent("a.js"), atomically: true, encoding: .utf8)
        try "function ("
            .write(to: dir.appendingPathComponent("broken.js"), atomically: true, encoding: .utf8)
        try "ignored".write(to: dir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)

        var failures: [String] = []
        let loaded = TerminalHintProviderStore.load(from: dir) { name, _ in failures.append(name) }
        XCTAssertEqual(loaded.map(\.name), ["a.js", "b.js"])
        XCTAssertEqual(failures, ["broken.js"])

        let store = TerminalHintProviderStore()
        let layout = TerminalLinks.layout(inANSI: "check foo bar", columns: 80)
        let matches = store.matches(in: layout, cwd: "/tmp", directory: dir)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].provider.value, "foo")
    }

    func testInstructionsExampleScriptLoadsAndMatchesUUID() throws {
        let provider = try TerminalHintProvider(
            name: "uuid.js",
            source: TerminalHintProviderInstructions.exampleScript
        )
        let layout = TerminalLinks.layout(inANSI: "order \(uuid1) ready", columns: 80)
        let found = provider.matches(in: layout, cwd: "/tmp")
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].provider.value, uuid1)
        XCTAssertEqual(found[0].provider.defaultAction, .copy(uuid1))
        XCTAssertEqual(found[0].provider.actions.map(\.actionKey), ["o", "y"])

        let instructions = TerminalHintProviderInstructions.text(
            directory: URL(fileURLWithPath: "/tmp/hint-providers")
        )
        XCTAssertTrue(instructions.contains("/tmp/hint-providers/<name>.js"))
        XCTAssertTrue(instructions.contains("function matcher(screen)"))
        XCTAssertTrue(instructions.contains("actionKey"))
        XCTAssertTrue(instructions.contains("actionLabel"))
    }

    func testConstAndArrowBindingsLoadAndMatchCleanly() throws {
        let provider = try TerminalHintProvider(name: "const-uuid.js", source: """
        const kind = "ORDER";
        const actionKey = "o";
        const actionLabel = "Open Order";
        const actor = "~/bin/open-order";
        const matcher = (screen) => {
          const idx = screen.text.indexOf("\(uuid1)");
          return idx === -1 ? [] : [{ start: idx, end: idx + 36, value: "\(uuid1)" }];
        };
        """)
        let layout = TerminalLinks.layout(inANSI: "id=\(uuid1)", columns: 80)
        let found = provider.matches(in: layout, cwd: "/tmp")
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].provider.kind, "ORDER")
        XCTAssertEqual(found[0].provider.actions.map(\.actionKey), ["o"])
        XCTAssertEqual(found[0].provider.actions.map(\.actionLabel), ["Open Order"])
    }
}

@MainActor
final class TerminalHintProviderControllerTests: XCTestCase {
    private let windowFrame = CGRect(x: 0, y: 0, width: 800, height: 600)

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
    }

    private struct ProviderScriptCall: Equatable {
        let script: String
        let match: ProviderTarget
        let key: Character?
        let label: String?
    }

    private struct TestHarness {
        let controller: HintModeController
        let keyInput: ProviderTestKeyCapture
        let overlay: ProviderTestOverlay
    }

    private func makeController(
        provider: ProviderTarget,
        onScript: @escaping @MainActor (ProviderScriptCall) -> Void = { _ in },
        onCopy: @escaping @MainActor (String) -> Void = { _ in },
        onURL: @escaping @MainActor (String) -> Void = { _ in }
    ) -> TestHarness {
        let keyInput = ProviderTestKeyCapture()
        let overlay = ProviderTestOverlay()
        var deps = HintModeController.Dependencies()
        deps.overlay = overlay
        deps.keyInput = keyInput
        deps.isTrusted = { true }
        deps.beep = {}
        deps.frontmostApp = { NSRunningApplication.current }
        deps.scanAX = {
            AXHintTargetFinder.Scan(
                targets: [HintTarget(frame: CGRect(x: 20, y: 60, width: 220, height: 16), provider: provider)],
                windowFrame: self.windowFrame
            )
        }
        deps.scanTerminal = { _, _ in KittyLinkScanner.Outcome() }
        deps.screenBounds = { $0 }
        deps.centerSmallHints = { false }
        deps.isControlHeld = { false }
        deps.copyToClipboard = onCopy
        deps.openURL = { url, _ in onURL(url) }
        deps.runProviderScript = { script, match, key, label, _ in
            onScript(ProviderScriptCall(script: script, match: match, key: key, label: label))
        }
        return TestHarness(
            controller: HintModeController(dependencies: deps), keyInput: keyInput, overlay: overlay
        )
    }

    func testProviderMatchWithoutDefaultOpensPopoverOnPlainPressAndRunsActorScript() async {
        let providerMatch = ProviderTarget(
            kind: "UUID",
            value: "123e4567-e89b-12d3-a456-426614174000",
            summary: "123e4567-e89b-12d3-a456-426614174000",
            cwd: "/Users/ship/src",
            defaultAction: nil,
            actions: [
                ProviderAction(
                    actionKey: "o",
                    actionLabel: "Inspect UUID",
                    subtitle: nil,
                    target: .script("~/bin/inspect-uuid")
                )
            ]
        )
        var scriptCalls: [ProviderScriptCall] = []
        let harness = makeController(
            provider: providerMatch,
            onScript: { scriptCalls.append($0) }
        )

        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }
        XCTAssertEqual(harness.overlay.shownHasIntents, [true])

        harness.keyInput.send(.letter(Character(harness.overlay.shownLabels[0]), shifted: false, control: false))
        XCTAssertTrue(harness.controller.isActive)
        XCTAssertEqual(harness.overlay.shownPopovers.count, 1)
        XCTAssertEqual(harness.overlay.shownPopovers[0].kindLabel, "UUID")
        XCTAssertEqual(harness.overlay.shownPopovers[0].intents.map(\.key), ["o"])

        harness.keyInput.send(.letter("o", shifted: false, control: false))
        XCTAssertFalse(harness.controller.isActive)
        XCTAssertEqual(scriptCalls, [
            ProviderScriptCall(
                script: "~/bin/inspect-uuid", match: providerMatch, key: "o", label: "Inspect UUID"
            )
        ])
    }

    func testProviderMatchWithDefaultRunsDefaultPlainAndPopoverOnControl() async {
        let providerMatch = ProviderTarget(
            kind: "UUID",
            value: "123e4567-e89b-12d3-a456-426614174000",
            summary: "123e4567-e89b-12d3-a456-426614174000",
            cwd: nil,
            defaultAction: .copy("123e4567-e89b-12d3-a456-426614174000"),
            actions: [
                ProviderAction(
                    actionKey: "o",
                    actionLabel: "Open Admin",
                    subtitle: nil,
                    target: .url("https://admin.example.com/123e4567-e89b-12d3-a456-426614174000")
                )
            ]
        )
        var copied: [String] = []
        var openedURLs: [String] = []
        let harness = makeController(
            provider: providerMatch,
            onCopy: { copied.append($0) },
            onURL: { openedURLs.append($0) }
        )

        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }
        harness.keyInput.send(.letter(Character(harness.overlay.shownLabels[0]), shifted: false, control: false))
        XCTAssertFalse(harness.controller.isActive)
        XCTAssertEqual(copied, ["123e4567-e89b-12d3-a456-426614174000"])

        harness.controller.toggle(button: .left)
        await waitUntil { !harness.overlay.shownLabels.isEmpty }
        harness.keyInput.send(.letter(Character(harness.overlay.shownLabels[0]), shifted: false, control: true))
        XCTAssertTrue(harness.controller.isActive)
        harness.keyInput.send(.letter("o", shifted: false, control: false))
        XCTAssertFalse(harness.controller.isActive)
        XCTAssertEqual(openedURLs, ["https://admin.example.com/123e4567-e89b-12d3-a456-426614174000"])
    }
}

@MainActor
private final class ProviderTestKeyCapture: HintKeyCapturing {
    var handler: ((HintKeyEvent) -> Void)?
    var classifier = HintKeyClassifier()
    func start() -> Bool { true }
    func stop() {}
    func send(_ event: HintKeyEvent) { handler?(event) }
}

@MainActor
private final class ProviderTestOverlay: HintOverlayPresenting {
    struct ShownPopover {
        let kindLabel: String
        let intents: [HintIntent]
    }

    private(set) var shownLabels: [String] = []
    private(set) var shownHasIntents: [Bool] = []
    private(set) var shownPopovers: [ShownPopover] = []

    func show(
        groups: [HintGrouping.Group],
        labels: [String],
        hasIntents: [Bool],
        windowFrame: CGRect,
        banner: String?
    ) {
        shownLabels = labels
        shownHasIntents = hasIntents
    }

    func showBanner(_ text: String, windowFrame: CGRect) {}
    func showPanes(_ panes: [(rect: CGRect, label: String?)], windowFrame: CGRect, banner: String?) {}
    func update(typed: String) {}
    func apply(_ effect: LabelSession.Effect) {}
    func zoomIn(area: CGRect, memberFrames: [CGRect], labels: [String], hasIntents: [Bool]) {}
    func setControlHeld(_ held: Bool) {}

    func showIntentPopover(
        target: CGRect,
        kindLabel: String,
        targetSummary: String,
        targetLabel: String,
        intents: [HintIntent]
    ) {
        shownPopovers.append(ShownPopover(kindLabel: kindLabel, intents: intents))
    }

    func hideIntentPopover() {}
    func hide() {
        shownLabels = []
        shownHasIntents = []
    }
}
