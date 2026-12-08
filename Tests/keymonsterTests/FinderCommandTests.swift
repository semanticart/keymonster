import AppKit
import XCTest
@testable import keymonster

final class FinderCommandTests: XCTestCase {
    func testEscapeDismissesWithoutModifiersOrWithControl() {
        XCTAssertEqual(FinderCommand.from(keyCode: 53, control: false), .dismiss)
        XCTAssertEqual(FinderCommand.from(keyCode: 53, control: true), .dismiss)
        XCTAssertNil(FinderCommand.from(keyCode: 53, modifiers: .command))
    }

    func testArrowsMoveTheSelectionIncludingFunctionAndNumericPadFlags() {
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]
        XCTAssertEqual(FinderCommand.from(keyCode: 125, modifiers: arrowFlags), .moveSelection(1))
        XCTAssertEqual(FinderCommand.from(keyCode: 126, modifiers: arrowFlags), .moveSelection(-1))
    }

    func testRejectsModifiedArrowAndReturnKeys() {
        XCTAssertNil(FinderCommand.from(keyCode: 125, modifiers: .command))
        XCTAssertNil(FinderCommand.from(keyCode: 126, modifiers: .shift))
        XCTAssertNil(FinderCommand.from(keyCode: 125, modifiers: .option))
        XCTAssertNil(FinderCommand.from(keyCode: 36, modifiers: .command))
        XCTAssertNil(FinderCommand.from(keyCode: 36, modifiers: .shift))
        XCTAssertNil(FinderCommand.from(keyCode: 45, modifiers: [.command, .control]))
    }

    func testCtrlNAndCtrlPMoveTheSelection() {
        XCTAssertEqual(FinderCommand.from(keyCode: 45, control: true), .moveSelection(1))
        XCTAssertEqual(FinderCommand.from(keyCode: 35, control: true), .moveSelection(-1))
        // Non-QWERTY layouts map via charactersIgnoringModifiers regardless of physical keyCode.
        XCTAssertEqual(
            FinderCommand.from(keyCode: 37, modifiers: .control, charactersIgnoringModifiers: "n"),
            .moveSelection(1)
        )
        XCTAssertEqual(
            FinderCommand.from(keyCode: 15, modifiers: .control, charactersIgnoringModifiers: "p"),
            .moveSelection(-1)
        )
        XCTAssertEqual(
            FinderCommand.from(
                keyCode: 0, modifiers: .control,
                charactersIgnoringModifiers: "j", supportsDetailScroll: true
            ),
            .scrollDetail(1)
        )
    }

    /// Plain N, P, J, K must reach the search field — they're ordinary typing.
    func testPlainLettersPassThroughToTheSearchField() {
        XCTAssertNil(FinderCommand.from(keyCode: 45, control: false))
        XCTAssertNil(FinderCommand.from(keyCode: 35, control: false))
        XCTAssertNil(FinderCommand.from(keyCode: 38, control: false, supportsDetailScroll: true))
        XCTAssertNil(FinderCommand.from(keyCode: 40, control: false, supportsDetailScroll: true))
    }

    func testCtrlJAndCtrlKScrollOnlyWhenSupported() {
        XCTAssertEqual(
            FinderCommand.from(keyCode: 38, control: true, supportsDetailScroll: true),
            .scrollDetail(1)
        )
        XCTAssertEqual(
            FinderCommand.from(keyCode: 40, control: true, supportsDetailScroll: true),
            .scrollDetail(-1)
        )
        XCTAssertNil(FinderCommand.from(keyCode: 38, control: true, supportsDetailScroll: false))
        XCTAssertNil(FinderCommand.from(keyCode: 40, control: true, supportsDetailScroll: false))
    }

    func testReturnAndKeypadEnterActivate() {
        XCTAssertEqual(FinderCommand.from(keyCode: 36, control: false), .activate)
        XCTAssertEqual(FinderCommand.from(keyCode: 76, control: false), .activate)
    }
}
