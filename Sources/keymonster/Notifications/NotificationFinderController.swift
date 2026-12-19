import AppKit
import os.log

private let log = Logger(subsystem: "keymonster", category: "notifications.finder")

/// Hosts `NotificationFinderContent` in a centered floating panel for
/// fuzzy-filtering, opening, acting on, and dismissing macOS notifications.
@MainActor
final class NotificationFinderController {
    @MainActor
    struct Dependencies {
        var makePanel: @MainActor () -> FloatingPanelWindow = {
            FloatingPanel(contentSize: FinderPanelSize.history)
        }
        var hostDependencies: FloatingPanelHost.Dependencies = .init()
        var isTrusted: @MainActor () -> Bool = { Paster.isTrusted }
        var requestAccess: @MainActor () -> Void = { Paster.requestAccess() }
        var scan: @MainActor () async -> NotificationScanResult = {
            await NotificationScanner.scanIncludingNotificationCenter()
        }
        var performAction: @MainActor (
            String, NotificationEntry, AXElementBox?
        ) async -> Bool = { action, entry, cached in
            await NotificationScanner.performAction(action, on: entry, cachedElement: cached)
        }
        var dismissAll: @MainActor (_ includeNotificationCenter: Bool) async -> Int = { includeNC in
            await NotificationScanner.dismissAllIncludingNotificationCenter(includeNotificationCenter: includeNC)
        }
    }

    private let deps: Dependencies
    private let host: FloatingPanelHost
    private let viewModel = NotificationFinderViewModel()
    private var elements: [Int: AXElementBox] = [:]
    private var didRequestAccess = false
    private var scanTask: Task<Void, Never>?
    private var activationGeneration = 0

    var isActive: Bool { host.isVisible || scanTask != nil }

    init(dependencies: Dependencies = Dependencies()) {
        self.deps = dependencies
        self.host = FloatingPanelHost(
            panel: dependencies.makePanel(),
            dependencies: dependencies.hostDependencies
        )
        host.onCommand = { [weak self] command in
            self?.handle(command)
        }
        host.onCustomKeyEvent = { [weak self] event in
            self?.handleCustomKey(event) ?? false
        }
        host.onHide = { [weak self] in
            self?.elements = [:]
        }

        let root = NotificationFinderContent(
            model: viewModel,
            onActivate: { [weak self] entry in self?.activate(entry) },
            onCustomAction: { [weak self] action, entry in self?.runCustomAction(action, on: entry) },
            onDismissEntry: { [weak self] entry in self?.dismissEntry(entry) },
            onDismissAll: { [weak self] in self?.dismissAll() }
        )
        host.setContent(root)
    }

    func toggle() {
        if isActive { dismiss() } else { show() }
    }

    func dismiss() {
        activationGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        host.hide()
    }

    private func show() {
        guard deps.isTrusted() else {
            log.info("notification finder needs Accessibility; prompting")
            if !didRequestAccess {
                didRequestAccess = true
                deps.requestAccess()
            }
            return
        }

        scanTask?.cancel()
        activationGeneration &+= 1
        let gen = activationGeneration
        let scan = deps.scan

        scanTask = Task { @MainActor [weak self] in
            let result = await scan()
            guard let self, !Task.isCancelled, self.activationGeneration == gen else { return }
            self.scanTask = nil
            self.elements = result.elements
            self.viewModel.present(items: result.entries)
            self.host.show()
        }
    }

    func handle(_ command: FinderCommand) {
        switch command {
        case .dismiss:
            dismiss()
        case .moveSelection(let delta):
            viewModel.moveSelection(by: delta)
        case .scrollDetail:
            break
        case .activate:
            if let entry = viewModel.selectedItem {
                activate(entry)
            }
        }
    }

    func handleCustomKey(_ event: NSEvent) -> Bool {
        guard let key = NotificationFinderKey.from(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        ), let entry = viewModel.selectedItem else {
            return false
        }
        switch key {
        case .dismissSelected:
            dismissEntry(entry)
            return true
        case .customAction(let index):
            let custom = entry.customActions
            guard custom.indices.contains(index) else { return false }
            runCustomAction(custom[index], on: entry)
            return true
        }
    }

    private func activate(_ entry: NotificationEntry) {
        let cached = elements[entry.id]
        let perform = deps.performAction
        dismiss()
        Task { @MainActor in
            _ = await perform(entry.primaryAction, entry, cached)
        }
    }

    private func runCustomAction(_ action: NotificationAction, on entry: NotificationEntry) {
        let cached = elements[entry.id]
        let perform = deps.performAction
        dismiss()
        Task { @MainActor in
            _ = await perform(action.rawAction, entry, cached)
        }
    }

    private func dismissEntry(_ entry: NotificationEntry) {
        guard let dismissAction = entry.dismissAction else { return }
        let cached = elements[entry.id]
        elements.removeValue(forKey: entry.id)
        let hasRemaining = viewModel.remove(id: entry.id)
        if !hasRemaining {
            dismiss()
        }
        let perform = deps.performAction
        Task { @MainActor in
            _ = await perform(dismissAction, entry, cached)
        }
    }

    func dismissAll() {
        let includeNotificationCenter = viewModel.items.contains { !$0.isLiveBanner }
        let runDismissAll = deps.dismissAll
        dismiss()
        Task { @MainActor in
            _ = await runDismissAll(includeNotificationCenter)
        }
    }
}
