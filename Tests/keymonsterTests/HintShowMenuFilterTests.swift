import XCTest
@testable import keymonster

final class HintShowMenuFilterTests: XCTestCase {
    func testShowMenuAloneOnTextAndGroupRolesIsNotClickable() {
        // SwiftUI selectable text and views with context menus expose AXShowMenu
        // without being primary click targets.
        XCTAssertFalse(HintTargetFilter.isClickable(role: "AXStaticText", actions: ["AXShowMenu"]))
        XCTAssertFalse(HintTargetFilter.isClickable(role: "AXGroup", actions: ["AXShowMenu"]))
        XCTAssertFalse(HintTargetFilter.isClickable(role: "AXHeading", actions: ["AXShowMenu"]))
    }

    func testPrimaryActionsAndMenuRolesRemainClickable() {
        // Primary actions still make text/group roles clickable.
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXStaticText", actions: ["AXPress"]))
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXStaticText", actions: ["AXShowMenu", "AXPress"]))
        // Real menu controls remain clickable by role.
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXMenuButton", actions: ["AXShowMenu"]))
        XCTAssertTrue(HintTargetFilter.isClickable(role: "AXPopUpButton", actions: ["AXShowMenu"]))
    }
}
