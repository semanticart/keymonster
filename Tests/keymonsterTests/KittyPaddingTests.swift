import XCTest
@testable import keymonster

/// Kitty's window padding, which its AX text area includes.
final class KittyPaddingTests: XCTestCase {
    func testInsetShrinksTheTextAreaToTheCellGrid() {
        let padding = KittyPadding(left: 10, top: 4, right: 6, bottom: 8)
        XCTAssertEqual(
            padding.inset(CGRect(x: 100, y: 50, width: 800, height: 480)),
            CGRect(x: 110, y: 54, width: 784, height: 468)
        )
    }

    func testInsetIgnoresPaddingThatSwallowsTheArea() {
        let area = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(KittyPadding(left: 8, top: 0, right: 8, bottom: 0).inset(area), area)
    }

    func testMeasuredPaddingBeyondTheConfigIsSplitEvenly() {
        XCTAssertEqual(
            KittyPadding.resolve(config: .zero, measuredHorizontal: 400, measuredVertical: 401),
            KittyPadding(left: 200, top: 200.5, right: 200, bottom: 200.5)
        )
    }

    func testConfigSplitWinsWhenItMatchesTheMeasurement() {
        let config = KittyPadding(left: 10, top: 4, right: 6, bottom: 8)
        XCTAssertEqual(KittyPadding.resolve(config: config, measuredHorizontal: 17, measuredVertical: 11), config)
    }

    func testMeasurementNoiseBelowZeroMeansNoPadding() {
        XCTAssertEqual(KittyPadding.resolve(config: .zero, measuredHorizontal: -1, measuredVertical: 0), .zero)
    }

    func testMeasuresPaddingFromTheFrameAndTheCellGridInPixels() {
        // A retina kitty window with 200pt set on every side (seen live).
        let measured = KittyPadding.measure(
            frame: CGRect(x: 0, y: 32, width: 1728, height: 1085),
            cellPixels: CGSize(width: 2652, height: 1369), scale: 2
        )
        XCTAssertEqual(measured.horizontal, 402)
        XCTAssertEqual(measured.vertical, 400.5)
    }

    func testReadsTheCellGridSizeFromATTY() throws {
        var ptyHost: Int32 = 0
        var ptyEnd: Int32 = 0
        var name = [CChar](repeating: 0, count: 128)
        var size = winsize(ws_row: 37, ws_col: 156, ws_xpixel: 2652, ws_ypixel: 1369)
        try XCTSkipIf(openpty(&ptyHost, &ptyEnd, &name, nil, &size) != 0, "no pty available")
        defer { close(ptyHost); close(ptyEnd) }
        XCTAssertEqual(
            KittyPadding.cellAreaInPixels(ttyPath: String(cString: name)),
            CGSize(width: 2652, height: 1369)
        )
    }

    func testATTYWithoutPixelSizesGivesNoCellGridSize() throws {
        var ptyHost: Int32 = 0
        var ptyEnd: Int32 = 0
        var name = [CChar](repeating: 0, count: 128)
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        try XCTSkipIf(openpty(&ptyHost, &ptyEnd, &name, nil, &size) != 0, "no pty available")
        defer { close(ptyHost); close(ptyEnd) }
        XCTAssertNil(KittyPadding.cellAreaInPixels(ttyPath: String(cString: name)))
        XCTAssertNil(KittyPadding.cellAreaInPixels(ttyPath: "/dev/nonexistent"))
    }

    func testParsesTheEdgesFromKittysConfigLoader() {
        XCTAssertEqual(
            KittyPadding.parse(Data("[4.0, 12.0, 5.0, 13.0]".utf8)),
            KittyPadding(left: 4, top: 12, right: 5, bottom: 13)
        )
        XCTAssertNil(KittyPadding.parse(Data("oops".utf8)))
    }

    func testLaunchOptionsPickUpConfigAndOverrides() {
        let args = ["kitty", "--config", "/a.conf", "-c", "/b.conf", "--config=/c.conf",
                    "-o", "window_padding_width=12", "--override=font_size=14", "--listen-on", "unix:/x"]
        let options = KittyPadding.launchOptions(fromArguments: args)
        XCTAssertEqual(options.configs, ["/a.conf", "/b.conf", "/c.conf"])
        XCTAssertEqual(options.overrides, ["window_padding_width 12", "font_size 14"])
    }

    func testSharedLayoutMatchesSinglePassScansAndHandlesLargeNonASCIIScreens() {
        let rule = String(repeating: "─", count: 30)
        let screen = (0..<60).map { row -> String in
            if row == 10 { return "│ https://example.com/item/\(row) 🎉 Sources/App.swift:12:4 │" }
            if row == 50 || row == 52 { return rule }
            if row == 48 { return "  ! make test" }
            return "│ 日本語のテキストと 🎉 ボーダー \(row) │"
        }.joined(separator: "\n")

        let layout = TerminalLinks.layout(inANSI: screen, columns: 200)
        XCTAssertEqual(TerminalLinks.find(in: layout), TerminalLinks.find(inANSI: screen, columns: 200))
        XCTAssertEqual(TerminalLinks.findPaths(in: layout), TerminalLinks.findPaths(inANSI: screen, columns: 200))
        let region = BangSuggestions.Region(columns: 0..<200, rows: 0..<60)
        XCTAssertEqual(
            BangSuggestions.find(in: layout, regions: [region]),
            BangSuggestions.find(inANSI: screen, columns: 200, regions: [region])
        )
        XCTAssertEqual(TerminalLinks.find(in: layout).map(\.url), ["https://example.com/item/10"])
        XCTAssertEqual(TerminalLinks.findPaths(in: layout).first?.text, "Sources/App.swift")
    }

    func testKittyPaddingCacheHitsSameSignatureAndInvalidatesOnChange() {
        KittyPadding.clearConfigCache()
        defer { KittyPadding.clearConfigCache() }

        var computations = 0
        let first = KittyPadding.configured(pid: 99_991, configSignature: "sig-1") {
            computations += 1
            return KittyPadding(left: 8, top: 8, right: 8, bottom: 8)
        }
        let second = KittyPadding.configured(pid: 99_991, configSignature: "sig-1") {
            computations += 1
            return KittyPadding(left: 16, top: 16, right: 16, bottom: 16)
        }
        let invalidated = KittyPadding.configured(pid: 99_991, configSignature: "sig-2") {
            computations += 1
            return KittyPadding(left: 20, top: 20, right: 20, bottom: 20)
        }

        XCTAssertEqual(computations, 2)
        XCTAssertEqual(first, second)
        XCTAssertEqual(invalidated, KittyPadding(left: 20, top: 20, right: 20, bottom: 20))
    }

    func testKittyPaddingNilFailureIsNotCached() {
        KittyPadding.clearConfigCache()
        defer { KittyPadding.clearConfigCache() }

        var calls = 0
        let first = KittyPadding.configured(pid: 99_992, configSignature: "sig-1") {
            calls += 1
            return nil
        }
        let second = KittyPadding.configured(pid: 99_992, configSignature: "sig-1") {
            calls += 1
            return KittyPadding(left: 12, top: 12, right: 12, bottom: 12)
        }

        XCTAssertEqual(first, .zero)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(second, KittyPadding(left: 12, top: 12, right: 12, bottom: 12))
    }
}
