import XCTest
@testable import keymonster

final class BangSuggestionsTests: XCTestCase {
    private let rule = String(repeating: "─", count: 40)

    private func screen(_ transcript: [String], typed: String = "") -> String {
        (transcript + [rule, "❯ \(typed)", rule, "  status"]).joined(separator: "\n")
    }

    private func find(_ text: String, columns: Int = 40) -> [BangSuggestion] {
        let region = BangSuggestions.Region(columns: 0..<columns, rows: 0..<40)
        return BangSuggestions.find(inANSI: text, columns: columns, regions: [region])
    }

    private func commands(_ transcript: [String]) -> [String] {
        find(screen(transcript)).map(\.target.command)
    }

    func testSuggestionOnItsOwnLineIsLocated() {
        XCTAssertEqual(find(screen(["Run this:", "  ! gh auth login"])), [
            BangSuggestion(
                target: BangTarget(command: "gh auth login", paneID: nil),
                span: CellSpan(row: 1, startColumn: 2, endColumn: 17)
            )
        ])
    }

    func testHardWrappedCommandIsRejoined() {
        XCTAssertEqual(commands(["  ! make release", "  VERSION=1.2.3", "", "  after"]),
                       ["make release VERSION=1.2.3"])
    }

    func testContinuationStopsAtListItemsAndOtherIndents() {
        XCTAssertEqual(commands(["  ! ls", "  - item", "  ! pwd", "    deeper"]), ["ls", "pwd"])
    }

    /// As kitty reports Claude Code's inline code.
    private func code(_ text: String) -> String { "\u{1b}[38:5:153m\(text)\u{1b}[39m" }

    func testBacktickedSuggestion() {
        XCTAssertEqual(commands(["type `! make run` first"]), ["make run"])
    }

    func testColoredSuggestionInProseEndsWithItsColor() {
        XCTAssertEqual(find(screen(["run " + code("! make test") + " then. ok"], typed: ""), columns: 40), [
            BangSuggestion(
                target: BangTarget(command: "make test", paneID: nil),
                span: CellSpan(row: 0, startColumn: 4, endColumn: 15)
            )
        ])
    }

    func testColoredSuggestionOpeningALineOfProse() {
        XCTAssertEqual(commands([code("! make run") + " starts it"]), ["make run"])
    }

    func testColoredSuggestionWrappedOverTwoLines() {
        XCTAssertEqual(commands(["  run " + code("! make release"), "  " + code("VERSION=1.2.3") + " now"]),
                       ["make release VERSION=1.2.3"])
    }

    func testUncoloredProseIsNotASuggestion() {
        XCTAssertEqual(commands(["or ! make test, ok"]), [])
    }

    func testBangInsideOrAloneInInlineCodeIsNotASuggestion() {
        XCTAssertEqual(commands(["such as " + code("if ! grep -q foo") + " or any " + code("!") + " here"]), [])
    }

    func testHighlightedCommandLineIsKeptWhole() {
        XCTAssertEqual(commands(["  ! \u{1b}[38;5;2mecho\u{1b}[39m hi"]), ["echo hi"])
    }

    func testBackgroundColorIsNotATextColor() {
        XCTAssertEqual(commands(["see \u{1b}[48;5;32m! this\u{1b}[0m"]), [])
    }

    func testPunctuationIsNotASuggestion() {
        XCTAssertEqual(commands(["Done! All good", "a != b"]), [])
    }

    func testInputBoxContentsAreIgnored() {
        XCTAssertEqual(find(screen([], typed: "! echo typed")), [])
    }

    func testNothingWithoutAnInputBox() {
        XCTAssertEqual(find("  ! gh auth login\n$ "), [])
    }

    func testTitledInputBoxRuleCounts() {
        let titled = String(repeating: "─", count: 30) + " name ──"
        let text = ["! ls", titled, "❯", rule].joined(separator: "\n")
        XCTAssertEqual(find(text).map(\.target.command), ["ls"])
    }

    func testEachTmuxPaneIsReadOnItsOwn() {
        let width = 30
        let edge = String(repeating: "─", count: width)
        func row(_ left: String, _ right: String) -> String {
            left.padding(toLength: width, withPad: " ", startingAt: 0) + "│" + right
        }
        let text = [
            row("  ! echo left", "  ! echo right"),
            row("  more", ""),
            edge + "┤" + edge,
            row("❯", "❯"),
            edge + "┤" + edge
        ].joined(separator: "\n")
        let panes = [
            TmuxPanes.Pane(left: 0, top: 0, width: width, height: 5, isActive: true, id: "%1"),
            TmuxPanes.Pane(left: width + 1, top: 0, width: width, height: 5, isActive: false, id: "%2")
        ]
        let found = BangSuggestions.find(inANSI: text, columns: 61, regions: BangSuggestions.regions(of: panes))
        XCTAssertEqual(found.map(\.target), [
            BangTarget(command: "echo left more", paneID: "%1"),
            BangTarget(command: "echo right", paneID: "%2")
        ])
        XCTAssertEqual(found.last?.span, CellSpan(row: 0, startColumn: 33, endColumn: 45))
    }

    func testTopStatusBarShiftsPaneRows() {
        let panes = TmuxPanes.parse("1 0 0 80 20 0 %4 top 2\n")
        XCTAssertEqual(BangSuggestions.regions(of: panes),
                       [BangSuggestions.Region(columns: 0..<80, rows: 2..<22, paneID: "%4")])
    }

    func testTypingIntoATmuxPaneDoesNotSubmit() {
        var calls: [[String]] = []
        let typed = BangSuggestions.type("find . -exec ls {} ;", intoPane: "%3", run: {
            calls.append($0)
            return Data()
        })
        XCTAssertTrue(typed)
        XCTAssertEqual(calls, [
            ["copy-mode", "-q", "-t", "%3"],
            ["select-pane", "-t", "%3"],
            ["send-keys", "-t", "%3", "-l", "!find . -exec ls {} \\;"]
        ])
    }

    func testTypingThroughKittyEscapesBackslashes() {
        var calls: [[String]] = []
        let typed = BangSuggestions.type(#"printf 'a\n'"#, kitty: {
            calls.append($0)
            return Data()
        })
        XCTAssertTrue(typed)
        XCTAssertEqual(calls, [["send-text", "--match", "state:focused", #"!printf 'a\\n'"#]])
    }

    func testTypingThroughKittyTargetsWindowIDWhenGiven() {
        var calls: [[String]] = []
        let typed = BangSuggestions.type("ls", windowID: 1, kitty: {
            calls.append($0)
            return Data()
        })
        XCTAssertTrue(typed)
        XCTAssertEqual(calls, [["send-text", "--match", "id:1", "!ls"]])
    }
}
