import XCTest
@testable import keymonster

final class ShortcutRegistryTests: XCTestCase {
    private let cmdA = Shortcut(keyCode: 0, carbonModifiers: CarbonModifierMask.command)
    private let cmdB = Shortcut(keyCode: 11, carbonModifiers: CarbonModifierMask.command)
    private let cmdC = Shortcut(keyCode: 8, carbonModifiers: CarbonModifierMask.command)

    private func makeHandlers(log: Box<[String]>) -> RegisteredShortcuts.Handlers {
        RegisteredShortcuts.Handlers(
            clipboard: { log.value.append("clipboard") },
            focusApps: { log.value.append("focus:\($0.map(\.name).joined(separator: ","))") },
            hintLeft: { log.value.append("hintLeft") },
            hintRight: { log.value.append("hintRight") },
            grid: { log.value.append("grid") },
            scroll: { log.value.append("scroll") },
            textJump: { log.value.append("textJump") },
            editInEditor: { log.value.append("editInEditor") },
            menuSearch: { log.value.append("menuSearch") },
            bookmarks: { log.value.append("bookmarks") },
            navigateNotifications: { log.value.append("navigateNotifications") },
            dismissNotifications: { log.value.append("dismissNotifications") },
            runScript: { log.value.append("script:\($0.displayName)") }
        )
    }

    func testBindingsSkipEmptyAppAndScriptEntriesAndPreserveOrder() {
        let log = Box<[String]>([])
        let registry = RegisteredShortcuts(
            clipboard: cmdA,
            appShortcuts: [
                AppShortcut(shortcut: cmdB, apps: []),
                AppShortcut(shortcut: cmdB, apps: [AppRef(bundleID: "com.apple.Safari", name: "Safari")])
            ],
            grid: cmdC,
            scriptShortcuts: [
                ScriptShortcut(shortcut: cmdA, path: ""),
                ScriptShortcut(shortcut: cmdC, path: "/tmp/run.sh")
            ]
        )

        let bindings = registry.bindings(handlers: makeHandlers(log: log))
        XCTAssertEqual(bindings.map(\.shortcut), [cmdA, cmdB, cmdC, cmdC])
        bindings.forEach { $0.action() }
        XCTAssertEqual(log.value, ["clipboard", "focus:Safari", "grid", "script:run.sh"])
    }

    func testSuspendHotkeysProducesNoBindings() {
        let log = Box<[String]>([])
        let registry = RegisteredShortcuts(clipboard: cmdA, suspendHotkeys: true)
        XCTAssertTrue(registry.bindings(handlers: makeHandlers(log: log)).isEmpty)
    }

    func testEditingConflictsIncludesIncompleteRowsWhileConflictsSkipsThem() {
        let registry = RegisteredShortcuts(
            clipboard: cmdA,
            appShortcuts: [AppShortcut(shortcut: cmdA, apps: [])],
            scriptShortcuts: [ScriptShortcut(shortcut: cmdB, path: "")]
        )
        XCTAssertTrue(registry.conflicts.isEmpty)
        XCTAssertEqual(registry.editingConflicts, [cmdA])
    }

    func testNavigateNotificationsBindingAndConflict() {
        let log = Box<[String]>([])
        let registry = RegisteredShortcuts(
            navigateNotifications: cmdA,
            dismissNotifications: cmdA
        )
        XCTAssertEqual(registry.conflicts, [cmdA])
        let bindings = registry.bindings(handlers: makeHandlers(log: log))
        XCTAssertEqual(bindings.count, 2)
        bindings.forEach { $0.action() }
        XCTAssertEqual(log.value, ["navigateNotifications", "dismissNotifications"])
    }
}

private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}
