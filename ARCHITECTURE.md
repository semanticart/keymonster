# Architecture

All paths are relative to `Sources/keymonster/`.

| File                                    | Responsibility                                                                                                                                                  |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `KeyMonsterApp.swift`                   | App entry point and `AppDelegate` — launches `NSApplication` directly and wires up the menu bar, status item, watcher, panel, hotkeys, and store. Also routes debug CLI runners (`snapshot`, `screencast`, etc.). |
| `AppMainMenu.swift`                     | AppKit main menu (`⌘,` Settings, `⌘W` Close, Edit, Window, Quit) replacing the SwiftUI `App` scene.                                                            |
| `SettingsWindowController.swift`        | Owns the single Settings `NSWindow`, handles reuse/deminiaturize, auto-sizes to tabs (`WindowFit`), and cleans up observers on close.                          |
| `ClipboardWatcher.swift`                | Polls `NSPasteboard` `changeCount` and reports new contents.                                                                                                    |
| `ClipboardHistory.swift`                | Observable history model with search matching, dedup, and size cap; `ClipItem` / `ClipContent` types (headless — no AppKit).                                    |
| `ClipboardHistory+AppKit.swift`         | The model's AppKit edge: pasteboard writer, app-icon lookup, `NSRunningApplication` convenience.                                                                |
| `ClipStore.swift`                       | `ClipStore` persistence protocol and the GRDB/SQLite implementation.                                                                                            |
| `HistoryViewModel.swift`                | Drives the panel's search, keyboard selection, and preview-pane scrolling.                                                                                      |
| `Panel.swift`                           | Hosts the clipboard history panel via `FloatingPanelHost`.                                                                                                      |
| `FinderPanelHost.swift`                 | Shared `FloatingPanel`, `FinderCommand` key mapping, and `FloatingPanelHost` lifecycle/key-monitor/IME host for all floating search panels.                     |
| `FinderPanelChrome.swift`               | Shared SwiftUI panel chrome (`FinderPanelContainer`, `FinderCenteredMessage`, `FinderSelectableRow`, `FinderPanelSize`) used by all three finder panels.        |
| `ModeCoordinator.swift`                 | `DismissibleMode` protocol and `ModeCoordinator`, ensuring at most one modal overlay or floating panel holds focus at a time.                                   |
| `ShortcutRegistry.swift`                | Canonical `RegisteredShortcuts` snapshot shared across hotkey registration, Settings conflict warnings, and the printable shortcut cheat sheet.                   |
| `AXElement.swift`                       | Shared `AXClient` accessibility IPC helpers, `AXElementRef` cycle-detection keys, and `AXElementBox` concurrency wrappers.                                     |
| `Subprocess.swift`                      | Shared bounded-memory, deadlock-free subprocess runner with `DispatchSource` pipe draining and `SIGTERM` → `SIGKILL` process-tree timeout escalation.          |
| `LRUCache.swift`                        | Generic fixed-capacity LRU cache supporting negative caching of optional values.                                                                                |
| `MenuContent.swift`                     | SwiftUI content of the history panel: header, search, list + detail split, footer.                                                                              |
| `DetailPanel.swift`                     | The right-hand preview pane that shows the selected item's full content.                                                                                        |
| `AppIconView.swift`                     | Draws the full-color app icon in code (from `icon.svg`'s geometry) for in-app and headless use.                                                                 |
| `MenuBarIcon.swift`                     | Draws the monochrome template glyph shown in the menu bar.                                                                                                      |
| `UIScale.swift`                         | The single scale factor applied to the panel and its contents.                                                                                                  |
| `Snapshot.swift`                        | Headless renderer (`keymonster snapshot`) that writes PNGs of the panel for design iteration.                                                                   |
| `SettingsView.swift`                    | Tabbed Settings UI — one tab per feature (General, Clipboard, Focus, Clicking, Text, Menus, Palette, Notifications, Scripts), each with a description.                        |
| `SettingsTabView.swift`                 | Shared Settings tab container and height capping so long tabs scroll instead of growing off-screen.                                                            |
| `ShortcutControls.swift`                | Reusable Settings pieces: the shortcut recorder, conflict/registration/Accessibility notices, the grouped section card, and the standard row shapes.           |
| `ShortcutSheet.swift`                   | Pure printable shortcut cheat-sheet model and US Letter pagination built from `RegisteredShortcuts`.                                                           |
| `ShortcutSheetPDF.swift`                | CoreGraphics PDF renderer for the printable shortcut cheat sheet.                                                                                              |
| `ScriptSettingsView.swift`              | The Scripts tab's rows (shortcut + script-file picker) and the last-failure notice with its Open Log button.                                                    |
| `AppSettings.swift`                     | Persisted settings, shortcut formatting, launch-at-login registration, and conflict detection.                                                                  |
| `Updater.swift`                         | Sparkle wrapper: daily/launch update checks, gentle reminders that badge the status item instead of stealing focus; inert in unbundled `swift run` builds.   |
| `HotkeyManager.swift`                   | Registers/unregisters the global hotkeys (history panel, focus, hint, grid, text-jump, edit-in-editor, menu-search, palette, dismiss-notifications, and script shortcuts).           |
| `AppFocuser.swift`                      | Focuses (or cycles through) the apps bound to a focus shortcut.                                                                                                 |
| `ScriptRunner.swift`                    | `ScriptShortcut` model, the pure script-file→process mapping (`ScriptInvocation`), and the background `Process` launcher.                                       |
| `ScriptLog.swift`                       | Appends sanitized failures off the main thread to a bounded `~/Library/Logs/keymonster/scripts.log` and publishes the latest failure per feature source.       |
| `Paster.swift`                          | Accessibility trust check/request and `⌘V` synthesis for auto-paste.                                                                                            |
| `Hints/HintModeController.swift`        | Orchestrates hint mode: scan → overlay → keystrokes → click.                                                                                                    |
| `Hints/GridModeController.swift`        | Orchestrates grid mode: initial label grid → pick a cell → keyboard-position grid, zoom per keystroke → click.                                                  |
| `Hints/GridHints.swift`                 | Pure geometry for the initial grid: a fine, evenly tiled grid whose cells carry two-character home-row labels for the first pick.                               |
| `Hints/GridDivision.swift`              | Pure geometry that splits a rect into keyboard-mirroring grid cells.                                                                                            |
| `Hints/GridZoom.swift`                  | Pure geometry for the grid loupe: how far the active region magnifies to fill the window, and where it draws.                                                   |
| `Hints/GridOverlay.swift`               | Transparent overlay that dims the surroundings and draws the grid's cells and key badges.                                                                       |
| `Hints/LabelSession.swift`              | The labeling/zoom state machine shared by hint mode and text jump: group, type, zoom, commit.                                                                   |
| `Hints/BadgeMetrics.swift`              | Badge font and box metrics, shared by grouping and the overlay view.                                                                                            |
| `Hints/HintLabels.swift`                | Two-letter label generation (home row first) and the typed-prefix state machine.                                                                                |
| `Hints/HintTargets.swift`               | Pure clickability/visibility heuristics and AX↔Cocoa coordinate conversion.                                                                                     |
| `Hints/HintScreens.swift`               | Finds the screen a target window sits on, so labels can hang just outside window edges.                                                                         |
| `Hints/AXHintTargetFinder.swift`        | Walks the frontmost window's accessibility tree to find clickable elements.                                                                                     |
| `Hints/HintOverlay.swift`               | Transparent click-through window that hosts the badges, scroll pane outlines, intent popover, and zoom panel, reusing the window when bounds match. |
| `Hints/OverlayWindow.swift`             | Shared click-through `.screenSaver`-level `NSWindow` factory for `HintOverlay` and `GridOverlay`.                                                              |
| `Hints/HintOverlayView.swift`           | The overlay's drawing: badges, caret pointers, cluster washes, banner, zoom panel.                                                                              |
| `Hints/HintIntents.swift`               | Pure Shift-held intent definitions for URL/file hint targets and anchored popover positioning (`HintIntentPopoverLayout`).                                    |
| `Hints/HintIntentPopoverDrawing.swift`  | CoreGraphics drawing for the anchored Shift-held intent popover card (`HintOverlayView` extension).                                                           |
| `Hints/HintGrouping.swift`              | Merges targets whose labels would collide into green area groups.                                                                                               |
| `Hints/HintZoom.swift`                  | Geometry of the zoomed view: panel placement, magnification, label spots.                                                                                       |
| `Hints/WindowCapture.swift`             | Screenshots the region beneath the overlay for the zoomed view.                                                                                                 |
| `Hints/ScreenGrab.swift`                | ScreenCaptureKit region grabber and tested display-clipping geometry (`CaptureGeometry`).                                                                     |
| `Hints/AXPrewarmer.swift`               | Pre-warms Chromium/Electron apps' accessibility trees on activation so hint mode opens faster.                                                                 |
| `Hints/WebApp.swift`                    | Classifies web-backed (Chromium/Electron) apps for pre-warming and AX tenacity retries.                                                                        |
| `Hints/ScrollModeController.swift`      | Orchestrates scroll mode: async pane scan → optional pane pick → `J`/`K` smooth scrolling.                                                                     |
| `Hints/AXScrollPaneFinder.swift`        | Walks the frontmost window's accessibility tree off the main thread to find visible scrollable panes.                                                          |
| `Hints/ScrollAnimator.swift`          | Pure scroll-step smoothing arithmetic for continuous wheel motion.                                                                                             |
| `Hints/ScrollWheel.swift`               | Scroll-mode activation rules and `CGEvent` scroll-wheel synthesis.                                                                                             |
| `Hints/ScrollDomainRule.swift`          | Pure per-site browser rule that picks the biggest scrollable pane for saved hostnames.                                                                         |
| `Hints/ScrollDomainsEditor.swift`       | Settings UI for editing `AppSettings.largestScrollDomains`.                                                                                                    |
| `Hints/TmuxPanes.swift`                 | Parses tmux client/pane layouts and computes per-pane frames inside kitty for scroll mode.                                                                     |
| `Hints/KittyPadding.swift`              | Measures and caches kitty's `window_padding_width` via `kitty +runpy` and `TIOCGWINSZ` pixel dimensions.                                                     |
| `Hints/TerminalPaths.swift`             | Pure regex candidate finder and filesystem resolver for `:line:col`-aware file paths on terminal grids.                                                        |
| `Hints/HintKeyClassifier.swift`         | `HintKeyEvent` plus the keystroke→event rules for the capture panel (pure, tested).                                                                             |
| `Hints/HintKeyPanel.swift`              | How the modes read keystrokes: an invisible non-activating key panel takes key focus and receives them via the responder chain — immune to Secure Keyboard Entry, needs no permission of its own. |
| `Hints/ModeDependencies.swift`          | Shared `@MainActor` protocols (`HintKeyCapturing`, `HintOverlayPresenting`, `GridOverlayPresenting`, `SmoothScrolling`) for injecting overlays, key panels, and scrollers into mode controllers. |
| `Hints/MouseClicker.swift`              | Synthesizes left/right clicks at a target's center.                                                                                                             |
| `Hints/TerminalLinks.swift`             | Pure link finder for terminal screen text: parses `get-text --ansi` (skipping SGR noise, honoring OSC 8 hyperlinks, joining soft-wrapped URLs) and lays characters on the cell grid. Also finds file-path candidates (`:line:col` aware) and `TerminalPathResolver` confirms them against the file system. Fully tested against captured kitty/tmux output. |
| `Hints/TerminalGrid.swift`              | The terminal's cell grid placed on screen: character cell widths, and turning cell spans into screen rects and hint targets. |
| `Hints/KittyRemote.swift`               | The kitty edge: runs `kitten @ ls` / `get-text` over kitty's `listen_on` socket (injectable runner), refuses split tabs, and `KittyLinkScanner` turns the focused window's links into hint targets using the AX text-area frame for cell size; committing one has kitty open the URL (`kitten @ action open_url`) rather than click. |
| `Hints/BangSuggestions.swift`           | Pure finder for the `! command` suggestions in a Claude Code transcript: per tmux pane (or the whole grid), only above its input box, rejoining hard-wrapped lines (mid-line ones are told apart by their inline-code color); also types a picked one into the pane (`tmux send-keys`) or kitty (`send-text`), unsubmitted. |
| `Hints/KittySocket.swift`               | Finds the socket a kitty process is listening on by asking the kernel (libproc, like `lsof -U`) instead of parsing its config; `choose` is pure and tested, and a test opens a real listening socket to exercise the libproc path. |
| `Hints/KittyHealth.swift`               | Pure step-by-step diagnosis of kitty link hints (running, socket, `kitten`, remote control, splits, tmux hyperlinks) with a fix per failure; `live()` gathers the real environment. Drives both the Settings status and the on-screen notice when a scan fails. |
| `Hints/KittySettingsSection.swift`      | The Mouse tab's "Kitty Link Hints" status and "Kitty Hint Providers" folder/LLM-instructions controls. |
| `Hints/TerminalHintProvider.swift`      | JavaScriptCore-backed matcher (`hint-providers/*.js`) for custom terminal targets (`actionKey`, `actionLabel`, `actor`) and thread-safe cached store. |
| `Hints/TerminalHintProviderInstructions.swift` | LLM-ready instructions and example script for writing Kitty hint provider scripts. |
| `Hints/TextJumpController.swift`        | Orchestrates text-jump mode: arm → pick character → label occurrences → place caret.                                                                            |
| `Hints/AXFocusedText.swift`             | Reads the focused text field's value/caret via AX and moves the caret; also whole-value read/write for Edit in Editor; `LiveAXTextTree` is the live tree the search below reads. |
| `Editor/ExternalEditor.swift`           | The pure half of Edit in Editor: file round-trip (one trailing newline), paragraph-aware whole-text read (Chromium's value drops blank lines), `$EDITOR` resolution order, the wrapper script, and per-terminal launch args. Fully tested. |
| `Editor/EditorSessionRunner.swift`      | Shared private temp-dir, wrapper-script, direct/terminal launch, status-file/termination polling, and cleanup runner used by `ExternalEditorController` and `BookmarksEditorController`. |
| `Editor/ExternalEditorController.swift` | Orchestrates Edit in Editor: capture the focused field, run the editor (directly for GUI editors, in a terminal for the rest), and write the result back on a clean exit. Its live edges are injectable (`Dependencies`), and the whole flow is tested against a fake field. |
| `Editor/LoginShellEnvironment.swift`    | Reads and caches the user's login-shell environment (`$PATH`, `$EDITOR`), coalescing concurrent cold loads.                                                   |
| `Editor/TerminalOpener.swift`           | `TerminalInstance` protocol and Launch Services launcher for running wrapper scripts in terminals.                                                             |
| `Editor/EmojiNames.swift`               | Maps Slack's AX emoji descriptions back into short names for Edit in Editor.                                                                                   |
| `Editor/EmojiNamesTable.swift`          | Generated emoji short-name lookup table used by `EmojiNames`.                                                                                                  |
| `Editor/EditorSettingsSection.swift`    | The Text tab's Edit in Editor controls: shortcut, editor command, terminal-app pick, and the latest failure.                                                    |
| `Hints/TextOccurrences.swift`           | Pure occurrence search over the `AXTextTree` protocol: native path (bounds on the field) with a leaf-node fallback for web content.                             |
| `MenuFinder/MenuBarItem.swift`          | The `MenuBarItem` value type plus the pure fuzzy matcher (`FuzzyMatch`) and ranked filter (`MenuItemFilter`) — no AppKit, fully tested.                         |
| `MenuFinder/AXMenuBarScanner.swift`     | Walks the frontmost app's menu bar via AX into actionable leaf items (with the `AXUIElement` to press for each), and presses the chosen one.                    |
| `MenuFinder/MenuFinderViewModel.swift`  | Drives the menu-finder panel's search, keyboard selection, and activation.                                                                                      |
| `MenuFinder/MenuFinderController.swift` | The floating menu-finder panel; `MenuFinderCommand` maps its keys to actions. Scans on show, presses the item back into the prior app on Return.                |
| `MenuFinder/MenuFinderContent.swift`    | SwiftUI content of the menu-finder panel: header, search, and the ranked single-column list.                                                                    |
| `Bookmarks/Bookmark.swift`              | The `Bookmark` value type plus the pure CSV parser (`BookmarkCSV`) and the fuzzy-ranked filter (`BookmarkFilter`, reusing `FuzzyMatch`) — title matches rank above url-only matches — no AppKit, fully tested. |
| `Bookmarks/ProviderInstructions.swift`  | The text behind Settings' "Copy Instructions for an LLM": provider script contract plus a full example (the example is test-loaded so it can't drift). |
| `Bookmarks/ScriptedProvider.swift`      | The Palette's scripting layer: `SuggestionProvider`, JavaScriptCore-backed `ScriptedProvider` (a script defines `suggest(query)` returning `{title, url}` rows) and `ProviderStore` (loads `providers/*.js` beside the CSV). |
| `Bookmarks/BookmarksStore.swift`        | Where the bookmarks CSV lives (`Application Support/keymonster/bookmarks.csv`); creates it with a header line if missing, loads/parses it on demand.           |
| `Bookmarks/BookmarksFinderViewModel.swift` | Drives the bookmarks-finder panel's search, keyboard selection, and activation.                                                                              |
| `Bookmarks/BookmarksFinderController.swift` | The floating bookmarks-finder panel; `BookmarksFinderCommand` maps its keys to actions. Loads the CSV fresh on show; Return opens the highlighted bookmark's URL in the default browser. |
| `Bookmarks/BookmarksFinderContent.swift` | SwiftUI content of the bookmarks-finder panel: header, search, and the ranked single-column list.                                                              |
| `Bookmarks/FaviconStore.swift`          | Fetches each bookmark's `/favicon.ico`, falling back to the icon its homepage declares (`FaviconLinkParser`); disk-caches the result, rows fall back to a generic glyph when there's none.                         |
| `Bookmarks/FaviconLinkParser.swift`     | Pulls the icon url out of a page's `<link rel="icon">` tag, for sites (Webflow, Squarespace, …) that don't serve a conventional `/favicon.ico`.                 |
| `Bookmarks/BookmarksEditorController.swift` | Opens the bookmarks CSV in the user's configured editor (the same settings as Edit in Editor) and waits for it to exit.                                      |
| `Bookmarks/ApplicationsProvider.swift`  | Built-in native `SuggestionProvider` that scans the Applications folders and offers fuzzy-matched apps (capped at 5) above bookmarks; toggled by the `appsInPalette` setting. |
| `Bookmarks/BookmarksSettingsSection.swift` | The Palette tab's controls, in three sections: shortcut; bookmarks (file path/count, Edit Bookmarks, Reveal in Finder, latest failure); providers (open folder, copy LLM instructions).                                 |
| `Notifications/NotificationDismissal.swift` | The pure half of dismiss-notifications: over the `NotificationTree` protocol, finds `AXNotificationCenter*` banners and stacks and picks their `Clear All` / `Close` action. Fully tested, including trees captured live from macOS 26. |
| `Notifications/NotificationDismisser.swift` | The live edge: reads Notification Center's windows via AX (not its menu bar) and presses the targets; debug-only `describeTargets` backs `keymonster notifscan`, a side-effect-free check. |
| `Notifications/NotificationEntry.swift` | Pure notification value model (`NotificationEntry`, `NotificationReader` over `NotificationReadingTree`), `FuzzyMatch`-backed `NotificationFilter`, and `NotificationFinderKey` shortcut mapping. |
| `Notifications/NotificationScanner.swift` | Live AX reader & executor: scans live banners, opens Notification Center via `com.apple.menuextra.clock` when needed, and re-acquires drawer items by signature to perform actions or dismiss. |
| `Notifications/NotificationFinderViewModel.swift` | Observable view model driving search filtering, selection wrapping, and inline dismissal removal for the notification palette. |
| `Notifications/NotificationFinderContent.swift` | SwiftUI split-pane view (`FinderPanelContainer`) for the Notification Finder Palette: live indicator, stack badges, detail preview, and action buttons. |
| `Notifications/NotificationFinderController.swift` | Floating notification finder panel (`FloatingPanelHost`, `DismissibleMode`) wired to `NotificationScanner` and `NotificationFinderViewModel`. |
| `Notifications/NotificationsSettingsSection.swift` | The Notifications tab: the navigate and dismiss shortcuts and what they do. |
| `AppPicker.swift`                       | AppKit bridges for choosing an app and fetching its icon, used by the focus-shortcut editor.                                                                    |
| `AXDump.swift`                          | Debug-only `axdump` and `scrollscan` CLI helpers for inspecting live AX trees and scroll panes.                                                                |
| `HintScanRunner.swift`                  | Debug-only `hintscan` CLI helper that traces hint-target AX passes against web apps.                                                                           |
| `KeySim.swift`                          | Debug-only `keysim` CLI runner for synthesizing keystrokes and captures in live integration tests.                                                             |
| `Screencast.swift`                      | Debug-only headless hero screencast frame recorder (`keymonster screencast`).                                                                                  |
| `ScreencastDemo.swift`                  | Debug-only seeded demo window geometry and fixtures for `Screencast`.                                                                                          |
| `ScreencastEditor.swift`                | Debug-only Edit-in-Editor scene played by `Screencast`.                                                                                                        |
| `ScreencastScroll.swift`                | Debug-only Scroll-mode scene played by `Screencast`.                                                                                                           |
| `ScreencastTextJump.swift`              | Debug-only Text-jump scene played by `Screencast`.                                                                                                             |

The persistence layer is kept behind the narrow `ClipStore` protocol so
`ClipboardHistory` can be tested against an in-memory SQLite store
(`SQLiteClipStore.inMemory()`). Tests live in `Tests/keymonsterTests/`.

## Testing against accessibility trees

Text jump's behaviour depends entirely on what shape of accessibility tree a
field turns out to have, and those shapes vary wildly between apps — a native
AppKit field answers per-character bounds, Chromium's editable containers answer
a degenerate rect and hide the real geometry on leaf `AXStaticText` nodes, and
Chrome's omnibox answers no geometry at all. Two layers cover that:

- **Recorded trees** (`TextOccurrenceTests`) — the search runs over the
  `AXTextTree` protocol, so tests feed it trees captured by hand from real apps.
  This is the only way to cover Chromium, and it runs in CI. When a new app
  misbehaves, capture its shape and add it here.
- **A live fixture** (`Sources/axfixture`, driven by `AXLiveTreeTests`) — a
  window of real controls, including a mimic of Chrome's geometry-less omnibox
  and a `WKWebView`. `make fixture` opens it to poke at by hand; `make axtest`
  runs the tests against it. Reading any accessibility tree needs the
  Accessibility grant — an untrusted process can't even read its own — so these
  skip unless whatever runs `swift test` has been granted it, and CI always
  skips them. The fixture is a separate executable target and never ships.

A fixture can't stand in for Chromium: `WKWebView` answers real bounds on the
container, so it takes the native path, while Chromium takes the leaf path. That
divergence is why the Chromium shapes live as recorded trees.
