import Combine
import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "app")

/// Process entry point. Normally launches the full menu-bar app; with a
/// `snapshot` argument it renders the history panel headlessly instead (see
/// `SnapshotRunner`) so the design can be iterated on autonomously, and with
/// `screencast` it records the website's scripted demo video frames (see
/// `ScreencastRunner`).
///
/// Those two are development tooling, so they and everything they drag in — the
/// seeded demo content, the cast scenes, the frame recorder — compile only in
/// debug. The released app is the menu-bar app and nothing else. `make
/// site-shots` and `make site-cast` build debug, so they still work.
@main
enum Entry {
    static func main() {
        #if DEBUG
        if CommandLine.arguments.dropFirst().contains("snapshot") {
            MainActor.assumeIsolated { SnapshotRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("screencast") {
            MainActor.assumeIsolated { ScreencastRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("axdump") {
            MainActor.assumeIsolated { AXDumpRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("notifscan") {
            MainActor.assumeIsolated { NotificationScanRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("scrollscan") {
            MainActor.assumeIsolated { ScrollScanRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("scrolltest") {
            MainActor.assumeIsolated { ScrollTestRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("keysim") {
            MainActor.assumeIsolated { KeySimRunner.main() }
        } else if CommandLine.arguments.dropFirst().contains("hintscan") {
            MainActor.assumeIsolated { HintScanRunner.main() }
        } else {
            MainActor.assumeIsolated { KeyMonsterApp.run() }
        }
        #else
        MainActor.assumeIsolated { KeyMonsterApp.run() }
        #endif
    }
}

enum KeyMonsterApp {
    @MainActor
    static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let history = ClipboardHistory()
    private var watcher: ClipboardWatcher?
    private var statusItem: NSStatusItem?
    private var panelController: PanelController?
    private let hotkeyManager = HotkeyManager()
    private let appFocuser = AppFocuser()
    private let hintMode = HintModeController()
    private let gridMode = GridModeController()
    private let scrollMode = ScrollModeController()
    private let textJumpMode = TextJumpController()
    private let externalEditor = ExternalEditorController()
    private let menuFinder = MenuFinderController()
    private let bookmarksFinder = BookmarksFinderController()
    private let modeCoordinator = ModeCoordinator()
    private let scriptRunner = ScriptRunner()
    private let updater = Updater()
    private var cancellables: Set<AnyCancellable> = []
    private let settingsWindowController = SettingsWindowController()
    private let axPrewarmer = AXPrewarmer()

    func applicationDidFinishLaunching(_ notification: Notification) {
        log.info("applicationDidFinishLaunching")
        NSApp.setActivationPolicy(.accessory)
        let menus = AppMainMenu.build(settingsTarget: self, settingsAction: #selector(showSettings))
        NSApp.mainMenu = menus.main
        NSApp.windowsMenu = menus.window
        axPrewarmer.start()
        DispatchQueue.global(qos: .utility).async { _ = LoginShellEnvironment.cached() }
        #if DEBUG
        // `--show-settings` opens the settings window at launch so live checks
        // (keysim shot:/click:) can look at it without driving the menu bar.
        if CommandLine.arguments.contains("--show-settings") {
            DispatchQueue.main.async { self.showSettings() }
        }
        #endif

        do {
            let store = try SQLiteClipStore(url: SQLiteClipStore.defaultURL())
            history.configure(store: store)
        } catch {
            log.error("SQLite setup failed: \(error)")
        }

        let watcher = ClipboardWatcher { [history] content, sourceApp, richData, richType in
            history.add(content, sourceApp: sourceApp, richTextData: richData, richTextType: richType)
        }
        watcher.start()
        self.watcher = watcher

        let panelController = PanelController(history: history)
        self.panelController = panelController
        registerModesAndHotkeys(panelController: panelController)

        // Before the status menu is built, so it can offer "Check for Updates".
        updater.start()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = buildStatusMenu()
        statusItem = item
        applyStatusIcon()

        if !AppSettings.shared.hasLaunched {
            AppSettings.shared.hasLaunched = true
            log.info("first run: showing settings")
            showSettings()
        }

        // Rebuild the status menu when a scheduled check finds an update (or
        // the user deals with it). Same next-runloop hop as the settings
        // subscription: @Published emits before the property lands.
        updater.$availableVersion
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.statusItem?.menu = self.buildStatusMenu()
                self.applyStatusIcon()
            }
            .store(in: &cancellables)
    }

    // MARK: - Status item

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        if let version = updater.availableVersion {
            let updateItem = NSMenuItem(
                title: "Update Available — \(version)…",
                action: #selector(checkForUpdates),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)
            menu.addItem(.separator())
        }
        let showItem = NSMenuItem(title: "Show Clipboard History", action: #selector(toggleHistory), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)
        if updater.isActive {
            let checkItem = NSMenuItem(
                title: "Check for Updates…",
                action: #selector(checkForUpdates),
                keyEquivalent: ""
            )
            checkItem.target = self
            menu.addItem(checkItem)
        }
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Key Monster", action: #selector(quit), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)
        return menu
    }

    /// The bitten-keyboard glyph, growing a dot in the bite while an update is
    /// available so the state is visible without opening the menu.
    private func applyStatusIcon() {
        let updateAvailable = updater.availableVersion != nil
        let icon = MenuBarIcon.image(badged: updateAvailable)
        icon.accessibilityDescription = updateAvailable
            ? "Key Monster — update available"
            : "Key Monster"
        statusItem?.button?.image = icon
    }

    @objc private func toggleHistory() {
        log.debug("toggleHistory")
        guard let panelController else { return }
        modeCoordinator.toggle(panelController) { panelController.toggle() }
    }

    @objc func showSettings() {
        log.info("showSettings")
        settingsWindowController.show()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        history.flush()
    }

    @objc private func checkForUpdates() {
        updater.checkForUpdates()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Hotkey

    private func registerModesAndHotkeys(panelController: PanelController) {
        for mode in [
            panelController as DismissibleMode, hintMode, gridMode, scrollMode,
            textJumpMode, menuFinder, bookmarksFinder
        ] {
            modeCoordinator.register(mode)
        }

        // Re-register hotkeys only when the RegisteredShortcuts snapshot actually
        // changes, so editing non-shortcut settings never bounces Carbon hotkeys.
        // objectWillChange fires before the new value lands, so we hop to the
        // next runloop turn (receive(on:)) to read settled values.
        AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { RegisteredShortcuts(settings: AppSettings.shared) }
            .removeDuplicates()
            .sink { [weak self] snapshot in
                self?.applyHotkeys(from: snapshot)
            }
            .store(in: &cancellables)
        applyHotkeys(from: RegisteredShortcuts(settings: AppSettings.shared))
    }

    private func applyHotkeys(from snapshot: RegisteredShortcuts) {
        if snapshot.suspendHotkeys {
            log.info("hotkeys suspended while recording")
            hotkeyManager.register([])
            AppSettings.shared.failedHotkeys = []
            return
        }
        let bindings = snapshot.bindings(handlers: makeHotkeyHandlers())
        log.info("registering \(bindings.count) hotkey(s)")
        AppSettings.shared.failedHotkeys = hotkeyManager.register(bindings)
    }

    private func makeHotkeyHandlers() -> RegisteredShortcuts.Handlers {
        RegisteredShortcuts.Handlers(
            clipboard: { [weak self] in
                guard let self, let panel = self.panelController else { return }
                self.modeCoordinator.toggle(panel) { panel.toggle() }
            },
            focusApps: { [weak self] apps in
                self?.modeCoordinator.dismissAll()
                self?.appFocuser.focus(apps)
            },
            hintLeft: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.hintMode) { self.hintMode.toggle(button: .left) }
            },
            hintRight: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.hintMode) { self.hintMode.toggle(button: .right) }
            },
            grid: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.gridMode) { self.gridMode.toggle() }
            },
            scroll: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.scrollMode) { self.scrollMode.toggle() }
            },
            textJump: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.textJumpMode) { self.textJumpMode.toggle() }
            },
            editInEditor: { [weak self] in
                self?.modeCoordinator.dismissAll()
                self?.externalEditor.trigger()
            },
            menuSearch: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.menuFinder) { self.menuFinder.toggle() }
            },
            bookmarks: { [weak self] in
                guard let self else { return }
                self.modeCoordinator.toggle(self.bookmarksFinder) { self.bookmarksFinder.toggle() }
            },
            dismissNotifications: { [weak self] in
                self?.modeCoordinator.dismissAll()
                NotificationDismisser.dismissAll()
            },
            runScript: { [weak self, scriptRunner] script in
                self?.modeCoordinator.dismissAll()
                scriptRunner.run(script)
            }
        )
    }
}
