import XCTest
@testable import keymonster

@MainActor
final class ModeCoordinatorTests: XCTestCase {
    private final class FakeMode: DismissibleMode {
        var isActive = false
        var dismissCount = 0

        func dismiss() {
            isActive = false
            dismissCount += 1
        }
    }

    func testToggleDismissesOtherActiveModesBeforeRunningAction() {
        let first = FakeMode()
        let second = FakeMode()
        first.isActive = true

        let coordinator = ModeCoordinator(modes: [first, second])
        coordinator.toggle(second) {
            second.isActive = true
        }

        XCTAssertFalse(first.isActive)
        XCTAssertEqual(first.dismissCount, 1)
        XCTAssertTrue(second.isActive)
        XCTAssertEqual(second.dismissCount, 0)
    }

    func testToggleDoesNotDismissTargetModeItself() {
        let mode = FakeMode()
        mode.isActive = true
        let coordinator = ModeCoordinator(modes: [mode])

        var actionCalls = 0
        coordinator.toggle(mode) {
            actionCalls += 1
            mode.dismiss()
        }

        XCTAssertEqual(actionCalls, 1)
        XCTAssertEqual(mode.dismissCount, 1)
        XCTAssertFalse(mode.isActive)
    }

    func testDismissAllDismissesEveryActiveMode() {
        let first = FakeMode()
        let second = FakeMode()
        let third = FakeMode()
        first.isActive = true
        third.isActive = true

        let coordinator = ModeCoordinator(modes: [first, second, third])
        coordinator.dismissAll()

        XCTAssertEqual(first.dismissCount, 1)
        XCTAssertEqual(second.dismissCount, 0)
        XCTAssertEqual(third.dismissCount, 1)
    }
}
