import Foundation

/// Canonical snapshot of all configured global shortcuts. Shared across
/// `AppDelegate` (hotkey registration), `SettingsView` (conflict warnings), and
/// `ShortcutSheet` (cheat-sheet conflict checks) so the binding order and
/// conflict rules cannot drift.
struct RegisteredShortcuts: Equatable {
    struct Handlers {
        var clipboard: () -> Void
        var focusApps: ([AppRef]) -> Void
        var hintLeft: () -> Void
        var hintRight: () -> Void
        var grid: () -> Void
        var scroll: () -> Void
        var textJump: () -> Void
        var editInEditor: () -> Void
        var menuSearch: () -> Void
        var bookmarks: () -> Void
        var dismissNotifications: () -> Void
        var runScript: (ScriptShortcut) -> Void
    }

    var clipboard: Shortcut?
    var appShortcuts: [AppShortcut]
    var hintLeft: Shortcut?
    var hintRight: Shortcut?
    var grid: Shortcut?
    var scroll: Shortcut?
    var textJump: Shortcut?
    var editInEditor: Shortcut?
    var menuSearch: Shortcut?
    var bookmarks: Shortcut?
    var dismissNotifications: Shortcut?
    var scriptShortcuts: [ScriptShortcut]
    var suspendHotkeys: Bool

    @MainActor
    init(settings: AppSettings) {
        self.init(
            clipboard: settings.shortcut,
            appShortcuts: settings.appShortcuts,
            hintLeft: settings.hintLeftShortcut,
            hintRight: settings.hintRightShortcut,
            grid: settings.gridShortcut,
            scroll: settings.scrollShortcut,
            textJump: settings.textJumpShortcut,
            editInEditor: settings.editInEditorShortcut,
            menuSearch: settings.menuSearchShortcut,
            bookmarks: settings.bookmarksShortcut,
            dismissNotifications: settings.dismissNotificationsShortcut,
            scriptShortcuts: settings.scriptShortcuts,
            suspendHotkeys: settings.suspendHotkeys
        )
    }

    init(
        clipboard: Shortcut? = nil,
        appShortcuts: [AppShortcut] = [],
        hintLeft: Shortcut? = nil,
        hintRight: Shortcut? = nil,
        grid: Shortcut? = nil,
        scroll: Shortcut? = nil,
        textJump: Shortcut? = nil,
        editInEditor: Shortcut? = nil,
        menuSearch: Shortcut? = nil,
        bookmarks: Shortcut? = nil,
        dismissNotifications: Shortcut? = nil,
        scriptShortcuts: [ScriptShortcut] = [],
        suspendHotkeys: Bool = false
    ) {
        self.clipboard = clipboard
        self.appShortcuts = appShortcuts
        self.hintLeft = hintLeft
        self.hintRight = hintRight
        self.grid = grid
        self.scroll = scroll
        self.textJump = textJump
        self.editInEditor = editInEditor
        self.menuSearch = menuSearch
        self.bookmarks = bookmarks
        self.dismissNotifications = dismissNotifications
        self.scriptShortcuts = scriptShortcuts
        self.suspendHotkeys = suspendHotkeys
    }

    init(_ input: ShortcutSheetInput) {
        self.init(
            clipboard: input.clipboard,
            appShortcuts: input.appShortcuts,
            hintLeft: input.hintLeft,
            hintRight: input.hintRight,
            grid: input.grid,
            scroll: input.scroll,
            textJump: input.textJump,
            editInEditor: input.editInEditor,
            menuSearch: input.menuSearch,
            bookmarks: input.bookmarks,
            dismissNotifications: input.dismissNotifications,
            scriptShortcuts: input.scripts
        )
    }

    private var singleShortcuts: [Shortcut?] {
        [
            clipboard, hintLeft, hintRight, grid, scroll, textJump,
            editInEditor, menuSearch, bookmarks, dismissNotifications
        ]
    }

    /// Shortcuts that will actually be registered as live global hotkeys.
    var activeShortcuts: [Shortcut] {
        singleShortcuts.compactMap { $0 }
            + appShortcuts.filter { !$0.apps.isEmpty }.compactMap(\.shortcut)
            + scriptShortcuts.filter { !$0.isEmpty }.compactMap(\.shortcut)
    }

    /// Conflicts among live-registered shortcuts.
    var conflicts: Set<Shortcut> {
        ShortcutConflicts.conflicting(activeShortcuts)
    }

    /// Conflicts across all configured rows in Settings (including rows whose
    /// app or script hasn't been picked yet).
    var editingConflicts: Set<Shortcut> {
        let all = singleShortcuts.compactMap { $0 }
            + appShortcuts.compactMap(\.shortcut)
            + scriptShortcuts.compactMap(\.shortcut)
        return ShortcutConflicts.conflicting(all)
    }

    func bindings(handlers: Handlers) -> [HotkeyBinding] {
        guard !suspendHotkeys else { return [] }

        var entries: [(shortcut: Shortcut?, action: () -> Void)] = [
            (clipboard, handlers.clipboard)
        ]
        for entry in appShortcuts where !entry.apps.isEmpty {
            let apps = entry.apps
            entries.append((entry.shortcut, { handlers.focusApps(apps) }))
        }
        entries.append(contentsOf: [
            (hintLeft, handlers.hintLeft),
            (hintRight, handlers.hintRight),
            (grid, handlers.grid),
            (scroll, handlers.scroll),
            (textJump, handlers.textJump),
            (editInEditor, handlers.editInEditor),
            (menuSearch, handlers.menuSearch),
            (bookmarks, handlers.bookmarks),
            (dismissNotifications, handlers.dismissNotifications)
        ])
        for script in scriptShortcuts where !script.isEmpty {
            entries.append((script.shortcut, { handlers.runScript(script) }))
        }
        return entries.compactMap { entry in
            guard let shortcut = entry.shortcut else { return nil }
            return HotkeyBinding(shortcut: shortcut, action: entry.action)
        }
    }
}
