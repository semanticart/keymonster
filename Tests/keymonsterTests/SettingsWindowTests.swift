import AppKit
import XCTest
@testable import keymonster

@MainActor
private final class FakeSettingsWindow: SettingsWindowing {
    var isMiniaturized = false
    private(set) var deminiaturizeCount = 0
    private(set) var makeKeyAndOrderFrontCount = 0

    func deminiaturize(_ sender: Any?) {
        deminiaturizeCount += 1
        isMiniaturized = false
    }

    func makeKeyAndOrderFront(_ sender: Any?) {
        makeKeyAndOrderFrontCount += 1
    }
}

@MainActor
private final class DummyMenuTarget: NSObject {
    @objc func openSettings() {}
}

@MainActor
final class AppMainMenuTests: XCTestCase {
    func testBuildsStandardMenusAndSettingsCommand() throws {
        let target = DummyMenuTarget()
        let action = #selector(DummyMenuTarget.openSettings)
        let menus = AppMainMenu.build(settingsTarget: target, settingsAction: action)

        XCTAssertEqual(menus.main.items.map(\.title), ["Key Monster", "File", "Edit", "Window"])

        let appMenu = try XCTUnwrap(menus.main.item(withTitle: "Key Monster")?.submenu)
        let settingsItem = try XCTUnwrap(appMenu.item(withTitle: "Settings…"))
        XCTAssertEqual(settingsItem.keyEquivalent, ",")
        XCTAssertEqual(settingsItem.keyEquivalentModifierMask, [.command])
        XCTAssertTrue(settingsItem.target === target)
        XCTAssertEqual(settingsItem.action, action)

        let quitItem = try XCTUnwrap(appMenu.item(withTitle: "Quit Key Monster"))
        XCTAssertEqual(quitItem.keyEquivalent, "q")
        XCTAssertEqual(quitItem.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(quitItem.action, #selector(NSApplication.terminate(_:)))

        let fileMenu = try XCTUnwrap(menus.main.item(withTitle: "File")?.submenu)
        let closeItem = try XCTUnwrap(fileMenu.item(withTitle: "Close"))
        XCTAssertEqual(closeItem.keyEquivalent, "w")
        XCTAssertEqual(closeItem.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(closeItem.action, #selector(NSWindow.performClose(_:)))

        let editMenu = try XCTUnwrap(menus.main.item(withTitle: "Edit")?.submenu)
        assertItem(editMenu, title: "Undo", key: "z", mods: [.command], action: Selector(("undo:")))
        assertItem(editMenu, title: "Redo", key: "z", mods: [.command, .shift], action: Selector(("redo:")))
        assertItem(editMenu, title: "Cut", key: "x", mods: [.command], action: #selector(NSText.cut(_:)))
        assertItem(editMenu, title: "Copy", key: "c", mods: [.command], action: #selector(NSText.copy(_:)))
        assertItem(editMenu, title: "Paste", key: "v", mods: [.command], action: #selector(NSText.paste(_:)))
        assertItem(editMenu, title: "Select All", key: "a", mods: [.command], action: #selector(NSText.selectAll(_:)))

        let minimizeItem = try XCTUnwrap(menus.window.item(withTitle: "Minimize"))
        XCTAssertEqual(minimizeItem.keyEquivalent, "m")
        XCTAssertEqual(minimizeItem.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(minimizeItem.action, #selector(NSWindow.performMiniaturize(_:)))
    }

    private func assertItem(
        _ menu: NSMenu,
        title: String,
        key: String,
        mods: NSEvent.ModifierFlags,
        action: Selector,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let item = menu.item(withTitle: title) else {
            return XCTFail("Missing menu item \(title)", file: file, line: line)
        }
        XCTAssertEqual(item.keyEquivalent, key, file: file, line: line)
        XCTAssertEqual(item.keyEquivalentModifierMask, mods, file: file, line: line)
        XCTAssertEqual(item.action, action, file: file, line: line)
    }
}

@MainActor
final class SettingsWindowControllerTests: XCTestCase {
    @MainActor
    private final class Harness {
        let center = NotificationCenter()
        var createdWindows: [FakeSettingsWindow] = []
        var activateCount = 0
        var cancelRecordingCount = 0

        lazy var controller: SettingsWindowController = {
            var deps = SettingsWindowController.Dependencies()
            deps.notificationCenter = center
            deps.activateApp = { [weak self] in self?.activateCount += 1 }
            deps.cancelRecording = { [weak self] in self?.cancelRecordingCount += 1 }
            deps.makeWindow = { [weak self] in
                let window = FakeSettingsWindow()
                self?.createdWindows.append(window)
                return SettingsWindowController.CreatedWindow(
                    window: window, sizeObservation: nil, observedObject: window
                )
            }
            return SettingsWindowController(dependencies: deps)
        }()
    }

    func testShowCreatesOneWindowAndReusesIt() {
        let harness = Harness()

        harness.controller.show()
        XCTAssertEqual(harness.createdWindows.count, 1)
        XCTAssertEqual(harness.activateCount, 1)
        XCTAssertEqual(harness.createdWindows[0].makeKeyAndOrderFrontCount, 1)

        harness.controller.show()
        XCTAssertEqual(harness.createdWindows.count, 1)
        XCTAssertEqual(harness.activateCount, 2)
        XCTAssertEqual(harness.createdWindows[0].makeKeyAndOrderFrontCount, 2)
    }

    func testShowDeminiaturizesAndReusesExistingWindow() {
        let harness = Harness()
        harness.controller.show()
        let window = harness.createdWindows[0]
        window.isMiniaturized = true

        harness.controller.show()
        XCTAssertEqual(harness.createdWindows.count, 1)
        XCTAssertEqual(window.deminiaturizeCount, 1)
        XCTAssertFalse(window.isMiniaturized)
        XCTAssertEqual(window.makeKeyAndOrderFrontCount, 2)
    }

    func testClosingWindowCancelsRecordingAndAllowsFreshWindowNextTime() {
        let harness = Harness()
        harness.controller.show()
        let first = harness.createdWindows[0]

        harness.center.post(name: NSWindow.willCloseNotification, object: first)
        XCTAssertEqual(harness.cancelRecordingCount, 1)

        harness.controller.show()
        XCTAssertEqual(harness.createdWindows.count, 2)
        XCTAssertFalse(harness.createdWindows[1] === first)
    }
}
