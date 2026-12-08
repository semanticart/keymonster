import AppKit
import XCTest
@testable import keymonster

@MainActor
private final class FakeFloatingPanel: FloatingPanelWindow {
    var isVisible = false
    var isKeyWindow = false
    var frame = NSRect(origin: .zero, size: FinderPanelSize.compact)
    var contentLayoutRect: NSRect { NSRect(origin: .zero, size: frame.size) }
    var contentView: NSView?
    var firstResponder: NSResponder?

    var becomesKeyOnOrderFront = true
    var onMakeKeyAndOrderFront: (() -> Void)?

    private(set) var makeKeyAndOrderFrontCount = 0
    private(set) var orderOutCount = 0

    func setFrameOrigin(_ point: NSPoint) {
        frame.origin = point
    }

    func makeKeyAndOrderFront(_ sender: Any?) {
        makeKeyAndOrderFrontCount += 1
        isVisible = true
        if becomesKeyOnOrderFront {
            isKeyWindow = true
        }
        onMakeKeyAndOrderFront?()
    }

    func orderOut(_ sender: Any?) {
        orderOutCount += 1
        isVisible = false
        isKeyWindow = false
    }
}

@MainActor
private final class FakeMode: DismissibleMode {
    var isActive = false
    private(set) var dismissCount = 0

    func dismiss() {
        isActive = false
        dismissCount += 1
    }
}

@MainActor
final class FloatingPanelHostTests: XCTestCase {
    @MainActor
    private final class Harness {
        let panel = FakeFloatingPanel()
        let center = NotificationCenter()
        var isAppActive = false
        var activateCalls = 0
        var installedMonitorCount = 0
        var removedMonitorCount = 0
        var activeMonitors = 0
        var scheduledWork: [() -> Void] = []
        var cancelledTimers = 0
        var hideCount = 0

        lazy var host: FloatingPanelHost = {
            var deps = FloatingPanelHost.Dependencies()
            deps.notificationCenter = center
            deps.isAppActive = { [weak self] in self?.isAppActive ?? false }
            deps.activateApp = { [weak self] in self?.activateCalls += 1 }
            deps.activeScreenVisibleFrame = { NSRect(x: 0, y: 0, width: 1440, height: 900) }
            deps.addLocalKeyMonitor = { [weak self] _ in
                self?.installedMonitorCount += 1
                self?.activeMonitors += 1
                return NSObject()
            }
            deps.removeMonitor = { [weak self] _ in
                self?.removedMonitorCount += 1
                self?.activeMonitors -= 1
            }
            deps.scheduleAfter = { [weak self] _, work in
                var cancelled = false
                self?.scheduledWork.append {
                    if !cancelled { work() }
                }
                return { [weak self] in
                    guard !cancelled else { return }
                    cancelled = true
                    self?.cancelledTimers += 1
                }
            }

            let host = FloatingPanelHost(panel: panel, dependencies: deps)
            host.onHide = { [weak self] in self?.hideCount += 1 }
            return host
        }()
    }

    func testShowKeepsPanelVisibleWhenKeyStatusIsDeferred() {
        let harness = Harness()
        harness.isAppActive = false
        harness.panel.becomesKeyOnOrderFront = false

        harness.host.show()

        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.activateCalls, 1)
        XCTAssertEqual(harness.panel.makeKeyAndOrderFrontCount, 1)
        XCTAssertEqual(harness.panel.orderOutCount, 0)
        XCTAssertEqual(harness.hideCount, 0)
        XCTAssertEqual(harness.installedMonitorCount, 1)
        XCTAssertEqual(harness.activeMonitors, 1)

        harness.isAppActive = true
        harness.panel.becomesKeyOnOrderFront = true
        harness.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        XCTAssertEqual(harness.panel.makeKeyAndOrderFrontCount, 2)
        XCTAssertTrue(harness.panel.isKeyWindow)
        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 0)
    }

    func testTransientResignKeyDuringAppActivationDoesNotHidePanel() {
        let harness = Harness()
        harness.isAppActive = false
        harness.panel.becomesKeyOnOrderFront = true

        harness.host.show()
        XCTAssertTrue(harness.host.isVisible)
        XCTAssertTrue(harness.panel.isKeyWindow)

        // Another Key Monster window (e.g. Settings) briefly steals key while
        // async app activation settles.
        harness.panel.isKeyWindow = false
        harness.center.post(name: NSWindow.didResignKeyNotification, object: harness.panel)

        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 0)
        XCTAssertEqual(harness.hideCount, 0)

        harness.isAppActive = true
        harness.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        XCTAssertEqual(harness.panel.makeKeyAndOrderFrontCount, 2)
        XCTAssertTrue(harness.panel.isKeyWindow)
        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 0)
    }

    func testResignKeyAfterActivationHidesPanel() {
        // After async activation finishes
        let deferred = Harness()
        deferred.isAppActive = false
        deferred.host.show()
        deferred.isAppActive = true
        deferred.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        deferred.panel.isKeyWindow = false
        deferred.center.post(name: NSWindow.didResignKeyNotification, object: deferred.panel)

        XCTAssertFalse(deferred.host.isVisible)
        XCTAssertEqual(deferred.panel.orderOutCount, 1)
        XCTAssertEqual(deferred.hideCount, 1)
        XCTAssertEqual(deferred.activeMonitors, 0)

        // When the app was already active at show() time
        let alreadyActive = Harness()
        alreadyActive.isAppActive = true
        alreadyActive.host.show()
        XCTAssertTrue(alreadyActive.host.isVisible)

        alreadyActive.panel.isKeyWindow = false
        alreadyActive.center.post(name: NSWindow.didResignKeyNotification, object: alreadyActive.panel)

        XCTAssertFalse(alreadyActive.host.isVisible)
        XCTAssertEqual(alreadyActive.panel.orderOutCount, 1)
        XCTAssertEqual(alreadyActive.hideCount, 1)
        XCTAssertEqual(alreadyActive.activeMonitors, 0)
    }

    func testActivationGraceExpiryDoesNotHidePanelAndReenablesFocusLossDismissal() {
        let harness = Harness()
        harness.isAppActive = false
        harness.host.show()
        XCTAssertEqual(harness.scheduledWork.count, 1)

        // Transient resign while still within grace period does not hide.
        harness.panel.isKeyWindow = false
        harness.center.post(name: NSWindow.didResignKeyNotification, object: harness.panel)
        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 0)

        // Grace timer expires without didBecomeActiveNotification: panel stays up.
        harness.scheduledWork[0]()
        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 0)
        XCTAssertEqual(harness.hideCount, 0)

        // Subsequent focus loss after grace expires dismisses as normal.
        harness.center.post(name: NSWindow.didResignKeyNotification, object: harness.panel)
        XCTAssertFalse(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 1)
        XCTAssertEqual(harness.hideCount, 1)
    }

    func testReentrantResignKeyDuringShowDoesNotHidePanel() {
        let harness = Harness()
        harness.isAppActive = true
        harness.panel.onMakeKeyAndOrderFront = { [weak harness] in
            guard let harness else { return }
            harness.center.post(name: NSWindow.didResignKeyNotification, object: harness.panel)
        }

        harness.host.show()

        XCTAssertTrue(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 0)
        XCTAssertEqual(harness.hideCount, 0)
    }

    func testExplicitHideWhileAwaitingActivationPreventsLateActivationFromReshowing() {
        let harness = Harness()
        harness.isAppActive = false

        harness.host.show()
        XCTAssertEqual(harness.panel.makeKeyAndOrderFrontCount, 1)
        XCTAssertEqual(harness.scheduledWork.count, 1)

        harness.host.hide()
        XCTAssertFalse(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 1)
        XCTAssertEqual(harness.cancelledTimers, 1)

        harness.isAppActive = true
        harness.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        XCTAssertFalse(harness.host.isVisible)
        XCTAssertEqual(harness.panel.makeKeyAndOrderFrontCount, 1)
    }

    func testAppResignActiveAfterActivationHidesEvenIfPanelNeverBecameKey() {
        let harness = Harness()
        harness.isAppActive = true
        harness.panel.becomesKeyOnOrderFront = false

        harness.host.show()
        XCTAssertTrue(harness.host.isVisible)
        XCTAssertFalse(harness.panel.isKeyWindow)

        harness.center.post(name: NSApplication.didResignActiveNotification, object: nil)

        XCTAssertFalse(harness.host.isVisible)
        XCTAssertEqual(harness.panel.orderOutCount, 1)
        XCTAssertEqual(harness.hideCount, 1)
    }

    func testRealFloatingPanelStaysVisibleWhenShownHeadlessly() {
        let host = FloatingPanelHost(contentSize: FinderPanelSize.compact)
        defer { host.hide() }

        host.show()
        XCTAssertTrue(host.isVisible)

        host.hide()
        XCTAssertFalse(host.isVisible)
    }

    func testPaletteToggleThroughModeCoordinatorAlwaysShowsAndSurvivesActivationRaces() {
        let harness = Harness()
        harness.isAppActive = false
        harness.panel.becomesKeyOnOrderFront = false

        var deps = BookmarksFinderController.Dependencies()
        deps.host = harness.host
        deps.loadBookmarks = { [Bookmark(id: 0, title: "Docs", url: "https://example.com")] }
        deps.loadProviders = { [] }

        let controller = BookmarksFinderController(dependencies: deps)
        let otherMode = FakeMode()
        otherMode.isActive = true
        let coordinator = ModeCoordinator(modes: [otherMode, controller])

        // First trigger dismisses active mode and shows Palette despite deferred key status.
        coordinator.toggle(controller) { controller.toggle() }
        XCTAssertFalse(otherMode.isActive)
        XCTAssertEqual(otherMode.dismissCount, 1)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(harness.panel.orderOutCount, 0)

        // Transient resign + delayed didBecomeActive keeps Palette visible and makes it key.
        harness.center.post(name: NSWindow.didResignKeyNotification, object: harness.panel)
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(harness.panel.orderOutCount, 0)

        harness.isAppActive = true
        harness.panel.becomesKeyOnOrderFront = true
        harness.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(harness.panel.isKeyWindow)
        XCTAssertEqual(harness.panel.orderOutCount, 0)

        // Second toggle dismisses cleanly.
        coordinator.toggle(controller) { controller.toggle() }
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(harness.panel.orderOutCount, 1)

        // Re-triggering shows it again without flashing/hiding.
        let orderOutsBeforeReshow = harness.panel.orderOutCount
        coordinator.toggle(controller) { controller.toggle() }
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(harness.panel.orderOutCount, orderOutsBeforeReshow)
    }
}
