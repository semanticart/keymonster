import AppKit
import ApplicationServices
import XCTest
@testable import keymonster

private final class FakeReadingTree: NotificationReadingTree {
    final class Node {
        let subrole: String?
        let label: String?
        let actions: [String]
        let children: [Node]

        init(
            _ subrole: String? = nil,
            label: String? = nil,
            actions: [String] = [],
            _ children: [Node] = []
        ) {
            self.subrole = subrole
            self.label = label
            self.actions = actions
            self.children = children
        }
    }

    func children(of element: Node) -> [Node] { element.children }
    func subrole(of element: Node) -> String? { element.subrole }
    func label(of element: Node) -> String? { element.label }
    func actionNames(of element: Node) -> [String] { element.actions }
    func perform(_ action: String, on element: Node) -> Bool { true }
}

@MainActor
private final class FakePanel: FloatingPanelWindow {
    var isVisible = false
    var isKeyWindow = false
    var frame = NSRect(origin: .zero, size: FinderPanelSize.history)
    var contentLayoutRect: NSRect { NSRect(origin: .zero, size: frame.size) }
    var contentView: NSView?
    var firstResponder: NSResponder?

    func setFrameOrigin(_ point: NSPoint) { frame.origin = point }

    func makeKeyAndOrderFront(_ sender: Any?) {
        isVisible = true
        isKeyWindow = true
    }

    func orderOut(_ sender: Any?) {
        isVisible = false
        isKeyWindow = false
    }
}

private enum SampleActions {
    static let show = "Name:Show\nTarget:0x0\nSelector:(null)"
    static let reply = "Name:Reply\nTarget:0x0\nSelector:(null)"
    static let details = "Name:Show Details\nTarget:0x0\nSelector:(null)"
    static let hideDetails = "Name:Hide Details\nTarget:0x0\nSelector:(null)"
    static let snooze = "Name:Snooze\nTarget:0x0\nSelector:(null)"
    static let close = "Name:Close\nTarget:0x0\nSelector:(null)"
    static let clearAll = "Name:Clear All\nTarget:0x0\nSelector:(null)"
}

final class NotificationFinderTests: XCTestCase {
    private typealias Node = FakeReadingTree.Node

    // MARK: - Reader & Parser

    func testReaderParsesLiveCommaSeparatedAndMultiChildLabels() {
        let liveBanner = Node(
            "AXNotificationCenterBanner",
            label: "Script Editor, Keymonster Test, Live spotlight check, extra",
            actions: ["AXPress", SampleActions.details, SampleActions.reply, SampleActions.show, SampleActions.close]
        )
        let twoPart = Node(
            "AXNotificationCenterAlert",
            actions: ["AXPress", SampleActions.close],
            [Node("AXStaticText", label: "Calendar"), Node("AXStaticText", label: "Design Sync")]
        )
        let stack = Node(
            "AXNotificationCenterBannerStack",
            label: "Messages, Alex Rivera, Coffee at 3?, stacked",
            actions: ["AXPress", SampleActions.show, SampleActions.clearAll],
            [Node("AXNotificationCenterBanner", label: "Messages, Alex, Coffee?",
                  actions: ["AXPress", SampleActions.close])]
        )
        let root = Node("AXSystemDialog", [liveBanner, twoPart, stack])

        let read = NotificationReader.read(
            in: FakeReadingTree(), roots: [root], actionNames: .english, isLiveBanner: true
        )
        XCTAssertEqual(read.count, 3)

        let first = read[0].entry
        XCTAssertEqual(first.appName, "Script Editor")
        XCTAssertEqual(first.title, "Keymonster Test")
        XCTAssertEqual(first.body, "Live spotlight check, extra")
        XCTAssertEqual(first.primaryAction, SampleActions.show)
        XCTAssertEqual(first.customActions.map(\.title), ["Reply"])
        XCTAssertEqual(first.dismissAction, SampleActions.close)

        let second = read[1].entry
        XCTAssertEqual(second.appName, "Calendar")
        XCTAssertEqual(second.title, "Design Sync")
        XCTAssertEqual(second.body, "")
        XCTAssertEqual(second.primaryAction, "AXPress")

        let third = read[2].entry
        XCTAssertTrue(third.isStack)
        XCTAssertEqual(third.appName, "Messages")
        XCTAssertEqual(third.title, "Alex Rivera")
        XCTAssertEqual(third.body, "Coffee at 3?")
        XCTAssertEqual(third.rawLabel, "Messages, Alex Rivera, Coffee at 3?, stacked")
        XCTAssertEqual(third.dismissAction, SampleActions.clearAll)
    }

    func testReaderExcludesShowAndHideDetailsInEnglishAndLocalizedTables() throws {
        let englishBanner = Node(
            "AXNotificationCenterBanner",
            label: "Mail, Receipt, Total $12",
            actions: [
                "AXPress", SampleActions.details, SampleActions.hideDetails,
                SampleActions.reply, SampleActions.snooze, SampleActions.show, SampleActions.close
            ]
        )
        let localizedTables: [String: Any] = [
            "de": [
                "Show": "Anzeigen",
                "Show Details": "Details einblenden",
                "Hide Details": "Details ausblenden",
                "Close": "Schließen"
            ]
        ]
        let localizedNames = NotificationActionNames.localized(fromTables: localizedTables)
        let germanBanner = Node(
            "AXNotificationCenterBanner",
            label: "Nachrichten, Anna, Hallo",
            actions: [
                "AXPress",
                "Name:Details einblenden\nTarget:0x0",
                "Name:Details ausblenden\nTarget:0x0",
                "Name:Antworten\nTarget:0x0",
                "Name:Anzeigen\nTarget:0x0",
                "Name:Schließen\nTarget:0x0"
            ]
        )

        let englishEntry = NotificationReader.read(
            in: FakeReadingTree(), roots: [englishBanner], actionNames: .english, isLiveBanner: true
        ).first?.entry
        XCTAssertEqual(englishEntry?.customActions.map(\.title), ["Reply", "Snooze"])

        let germanEntry = NotificationReader.read(
            in: FakeReadingTree(), roots: [germanBanner], actionNames: localizedNames, isLiveBanner: true
        ).first?.entry
        XCTAssertEqual(germanEntry?.primaryAction, "Name:Anzeigen\nTarget:0x0")
        XCTAssertEqual(germanEntry?.customActions.map(\.title), ["Antworten"])
        XCTAssertEqual(germanEntry?.dismissAction, "Name:Schließen\nTarget:0x0")

        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: DismissNames.loctableURL.path),
            "no Notification Center loctable on this macOS"
        )
        let liveNames = NotificationActionNames.localized()
        XCTAssertTrue(liveNames.ignoredCustom.contains("Details einblenden"))
        XCTAssertTrue(liveNames.ignoredCustom.contains("Afficher les détails"))
        XCTAssertTrue(liveNames.show.contains("Anzeigen"))
    }

    // MARK: - Fuzzy Filter

    func testFilterMatchesAcrossAppTitleAndBodyAndPreservesEmptyOrder() {
        let slack = makeNotificationEntry(id: 0, app: "Slack", title: "Maya Patel", body: "Check PR #84")
        let github = makeNotificationEntry(id: 1, app: "GitHub", title: "CI Passed", body: "184 tests green")
        let items = [slack, github]

        XCTAssertEqual(NotificationFilter.filter(items, query: "   "), items)
        XCTAssertEqual(NotificationFilter.filter(items, query: "maya pr"), [slack])
        XCTAssertEqual(NotificationFilter.filter(items, query: "tests"), [github])
    }

    // MARK: - Key Mapping

    func testNotificationFinderKeyMapsDismissAndCustomActions() {
        XCTAssertEqual(
            NotificationFinderKey.from(keyCode: 2, modifiers: .control, charactersIgnoringModifiers: "d"),
            .dismissSelected
        )
        XCTAssertEqual(
            NotificationFinderKey.from(keyCode: 51, modifiers: .command),
            .dismissSelected
        )
        XCTAssertEqual(
            NotificationFinderKey.from(keyCode: 18, modifiers: .command, charactersIgnoringModifiers: "1"),
            .customAction(0)
        )
        XCTAssertEqual(
            NotificationFinderKey.from(keyCode: 20, modifiers: .command, charactersIgnoringModifiers: "3"),
            .customAction(2)
        )
        // Plain typing never triggers palette shortcuts.
        XCTAssertNil(NotificationFinderKey.from(keyCode: 2, modifiers: [], charactersIgnoringModifiers: "d"))
        XCTAssertNil(NotificationFinderKey.from(keyCode: 18, modifiers: [], charactersIgnoringModifiers: "1"))
    }

    // MARK: - ViewModel

    @MainActor
    func testViewModelFiltersNavigatesAndRemovesCleanly() {
        let model = NotificationFinderViewModel()
        let first = makeNotificationEntry(id: 0, app: "Slack", title: "Maya", body: "Hello")
        let second = makeNotificationEntry(id: 1, app: "GitHub", title: "CI", body: "Passed")
        let third = makeNotificationEntry(id: 2, app: "Mail", title: "Receipt", body: "April")

        model.present(items: [first, second, third])
        XCTAssertEqual(model.selectedID, 0)

        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedID, 1)
        XCTAssertTrue(model.remove(id: 1))
        XCTAssertEqual(model.selectedID, 2)

        model.searchText = "slk"
        XCTAssertEqual(model.filteredItems, [first])
        XCTAssertEqual(model.selectedID, 0)
    }
}

final class NotificationFinderControllerTests: XCTestCase {
    @MainActor
    func testControllerScansActivatesDismissesAndRunsCustomActions() async throws {
        let panel = FakePanel()
        var performed: [(String, Int)] = []
        let scanResult = NotificationScanResult(
            entries: [
                makeNotificationEntry(id: 0, app: "Slack", title: "Maya", body: "PR comment"),
                makeNotificationEntry(id: 1, app: "Calendar", title: "Sync", body: "In 5m")
            ],
            elements: [
                0: AXElementBox(element: AXUIElementCreateApplication(1)),
                1: AXElementBox(element: AXUIElementCreateApplication(1))
            ]
        )

        let controller = NotificationFinderController(dependencies: NotificationFinderController.Dependencies(
            makePanel: { panel },
            hostDependencies: makeHostDeps(),
            isTrusted: { true },
            requestAccess: {},
            scan: { scanResult },
            performAction: { action, entry, _ in
                performed.append((action, entry.id))
                return true
            },
            dismissAll: { _ in 2 }
        ))

        controller.toggle()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(panel.isVisible)

        let cmd1 = keyEvent("1", keyCode: 18, modifiers: .command)
        XCTAssertTrue(controller.handleCustomKey(cmd1))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(performed.first?.0, SampleActions.reply)

        controller.toggle()
        try await Task.sleep(for: .milliseconds(40))
        let ctrlD = keyEvent("d", keyCode: 2, modifiers: .control)
        XCTAssertTrue(controller.handleCustomKey(ctrlD))
        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(controller.handleCustomKey(ctrlD))
        XCTAssertFalse(controller.isActive)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(performed.map(\.0), [SampleActions.reply, SampleActions.close, SampleActions.close])
    }

    @MainActor
    func testControllerDismissAllPassesIncludeNotificationCenterFlagAndHidesPanel() async throws {
        @MainActor final class ScanStub {
            var entries: [NotificationEntry]
            init(_ entries: [NotificationEntry]) { self.entries = entries }
        }
        let panel = FakePanel()
        var recordedFlags: [Bool] = []
        let stub = ScanStub([
            makeNotificationEntry(id: 0, app: "Slack", title: "Live", body: "Banner", isLiveBanner: true)
        ])

        let controller = NotificationFinderController(dependencies: NotificationFinderController.Dependencies(
            makePanel: { panel },
            hostDependencies: makeHostDeps(),
            isTrusted: { true },
            requestAccess: {},
            scan: { NotificationScanResult(entries: stub.entries, elements: [:]) },
            performAction: { _, _, _ in true },
            dismissAll: { includeNC in
                recordedFlags.append(includeNC)
                return 1
            }
        ))

        controller.toggle()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(panel.isVisible)
        controller.dismissAll()
        XCTAssertFalse(panel.isVisible)
        try await Task.sleep(for: .milliseconds(30))

        stub.entries = [
            makeNotificationEntry(id: 0, app: "Slack", title: "Live", body: "Banner", isLiveBanner: true),
            makeNotificationEntry(id: 1, app: "Mail", title: "Stored", body: "In NC", isLiveBanner: false)
        ]
        controller.toggle()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(panel.isVisible)
        controller.dismissAll()
        XCTAssertFalse(panel.isVisible)
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(recordedFlags, [false, true])
    }

    @MainActor
    private func makeHostDeps() -> FloatingPanelHost.Dependencies {
        var hostDeps = FloatingPanelHost.Dependencies()
        hostDeps.isAppActive = { true }
        hostDeps.activateApp = {}
        hostDeps.activeScreenVisibleFrame = { NSRect(x: 0, y: 0, width: 1440, height: 900) }
        hostDeps.addLocalKeyMonitor = { _ in "mon" }
        hostDeps.removeMonitor = { _ in }
        return hostDeps
    }

    private func keyEvent(_ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: chars,
            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode
        )!
    }
}

private func makeNotificationEntry(
    id: Int, app: String, title: String, body: String, isLiveBanner: Bool = true
) -> NotificationEntry {
    NotificationEntry(
        id: id,
        subrole: "AXNotificationCenterBanner",
        appName: app,
        title: title,
        body: body,
        rawLabel: "\(app), \(title), \(body)",
        isStack: false,
        isLiveBanner: isLiveBanner,
        primaryAction: SampleActions.show,
        dismissAction: SampleActions.close,
        actions: [
            NotificationAction(id: 0, title: "Open", rawAction: SampleActions.show, kind: .open),
            NotificationAction(id: 1, title: "Reply", rawAction: SampleActions.reply, kind: .custom),
            NotificationAction(id: 2, title: "Close", rawAction: SampleActions.close, kind: .dismiss)
        ]
    )
}
