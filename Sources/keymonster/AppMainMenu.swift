import AppKit

/// Standard AppKit menu bar for Key Monster so `⌘,` opens Settings, `⌘W`
/// closes the active window, and text editing/window commands work in Settings
/// and floating panels without a SwiftUI `App` scene.
@MainActor
enum AppMainMenu {
    struct Menus {
        let main: NSMenu
        let window: NSMenu
    }

    static func build(settingsTarget: AnyObject, settingsAction: Selector) -> Menus {
        let main = NSMenu()
        let windowMenu = makeWindowMenu()

        main.addItem(makeSubmenuItem(
            title: "Key Monster",
            submenu: makeAppMenu(settingsTarget: settingsTarget, settingsAction: settingsAction)
        ))
        main.addItem(makeSubmenuItem(title: "File", submenu: makeFileMenu()))
        main.addItem(makeSubmenuItem(title: "Edit", submenu: makeEditMenu()))
        main.addItem(makeSubmenuItem(title: "Window", submenu: windowMenu))

        return Menus(main: main, window: windowMenu)
    }

    private static func makeSubmenuItem(title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private static func makeMenuItem(
        title: String,
        action: Selector,
        keyEquivalent: String,
        modifiers: NSEvent.ModifierFlags = [.command],
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = keyEquivalent.isEmpty ? [] : modifiers
        item.target = target
        return item
    }

    private static func makeAppMenu(settingsTarget: AnyObject, settingsAction: Selector) -> NSMenu {
        let menu = NSMenu(title: "Key Monster")
        menu.addItem(makeMenuItem(
            title: "Settings…", action: settingsAction, keyEquivalent: ",", target: settingsTarget
        ))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(
            title: "Hide Key Monster", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"
        ))
        menu.addItem(makeMenuItem(
            title: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h",
            modifiers: [.command, .option]
        ))
        menu.addItem(makeMenuItem(
            title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""
        ))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(
            title: "Quit Key Monster", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        ))
        return menu
    }

    private static func makeFileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(makeMenuItem(
            title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"
        ))
        return menu
    }

    private static func makeEditMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(makeMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        menu.addItem(makeMenuItem(
            title: "Redo", action: Selector(("redo:")), keyEquivalent: "z", modifiers: [.command, .shift]
        ))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        menu.addItem(makeMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        menu.addItem(makeMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        menu.addItem(makeMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        return menu
    }

    private static func makeWindowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(makeMenuItem(
            title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"
        ))
        menu.addItem(makeMenuItem(
            title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""
        ))
        return menu
    }
}
