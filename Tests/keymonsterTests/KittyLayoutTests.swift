import XCTest
@testable import keymonster

private func kittyTab(from json: String) throws -> [String: Any] {
    let obj = try JSONSerialization.jsonObject(with: Data(json.utf8))
    return try XCTUnwrap(obj as? [String: Any])
}

private func assertKittyRect(
    _ actual: CGRect?,
    equals expected: CGRect,
    accuracy: CGFloat = 0.0001,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let actual else {
        XCTFail("Expected rect \(expected), got nil", file: file, line: line)
        return
    }
    XCTAssertEqual(actual.minX, expected.minX, accuracy: accuracy, file: file, line: line)
    XCTAssertEqual(actual.minY, expected.minY, accuracy: accuracy, file: file, line: line)
    XCTAssertEqual(actual.width, expected.width, accuracy: accuracy, file: file, line: line)
    XCTAssertEqual(actual.height, expected.height, accuracy: accuracy, file: file, line: line)
}

final class KittyLayoutTests: XCTestCase {
    private func sidebarSplitsTab(sidebarFocused: Bool) -> String {
        """
        {
          "is_active": true,
          "layout": "splits",
          "groups": [
            {"id": 1, "windows": [1]},
            {"id": 5, "windows": [14]}
          ],
          "layout_state": {
            "pairs": {"bias": 0.75, "one": 1, "two": 5}
          },
          "windows": [
            {
              "id": 1, "columns": 152, "lines": 58,
              "is_active": \(!sidebarFocused), "is_focused": \(!sidebarFocused),
              "pid": 91593, "cwd": "/Users/ship",
              "foreground_processes": [{"pid": 91647, "cmdline": ["tmux", "a"]}]
            },
            {
              "id": 14, "columns": 50, "lines": 58,
              "is_active": \(sidebarFocused), "is_focused": \(sidebarFocused),
              "pid": 39575, "cwd": "/Users/ship",
              "foreground_processes": [{"pid": 39575, "cmdline": ["bash", "tmux-sidebar.sh"]}]
            }
          ]
        }
        """
    }

    func testSplitsRightSidebarPicksMainWindowRegardlessOfFocus() throws {
        for sidebarFocused in [false, true] {
            let parsed = try kittyTab(from: sidebarSplitsTab(sidebarFocused: sidebarFocused))
            let primary = KittyLayout.primaryWindow(inTab: parsed)
            XCTAssertEqual(primary?.id, 1)
            XCTAssertEqual(primary?.columns, 152)
            XCTAssertEqual(primary?.lines, 58)
            XCTAssertEqual(primary?.foregroundPIDs, [91647])
            XCTAssertEqual(primary?.ttyPIDs, [91647, 91593])
            assertKittyRect(primary?.normalizedRect, equals: CGRect(x: 0, y: 0, width: 0.75, height: 1))
        }
    }

    func testSplitsLeftSidebarPlacesMainWindowOnRight() throws {
        let json = """
        {
          "layout": "splits",
          "groups": [{"id": 5, "windows": [14]}, {"id": 1, "windows": [1]}],
          "layout_state": {"pairs": {"bias": 0.25, "one": 5, "two": 1}},
          "windows": [
            {"id": 14, "columns": 50, "lines": 58, "is_focused": true},
            {"id": 1, "columns": 152, "lines": 58, "is_focused": false}
          ]
        }
        """
        let primary = KittyLayout.primaryWindow(inTab: try kittyTab(from: json))
        XCTAssertEqual(primary?.id, 1)
        assertKittyRect(primary?.normalizedRect, equals: CGRect(x: 0.25, y: 0, width: 0.75, height: 1))
    }

    func testNestedSplitsComputeAllLeavesAndPickLargest() throws {
        let json = """
        {
          "layout": "splits",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}, {"id": 3, "windows": [3]}],
          "layout_state": {
            "pairs": {
              "bias": 0.6,
              "one": 1,
              "two": {"horizontal": false, "bias": 0.25, "one": 2, "two": 3}
            }
          },
          "windows": [
            {"id": 1, "columns": 120, "lines": 60},
            {"id": 2, "columns": 80, "lines": 15},
            {"id": 3, "columns": 80, "lines": 45}
          ]
        }
        """
        let parsed = try kittyTab(from: json)
        let visible = try XCTUnwrap(KittyLayout.visibleWindows(inTab: parsed))
        XCTAssertEqual(visible.count, 3)
        assertKittyRect(visible[0].normalizedRect, equals: CGRect(x: 0, y: 0, width: 0.6, height: 1))
        assertKittyRect(visible[1].normalizedRect, equals: CGRect(x: 0.6, y: 0, width: 0.4, height: 0.25))
        assertKittyRect(visible[2].normalizedRect, equals: CGRect(x: 0.6, y: 0.25, width: 0.4, height: 0.75))
        XCTAssertEqual(KittyLayout.primaryWindow(inTab: parsed)?.id, 1)
    }

    func testEqualAreaTieBreaksOnFocusedWindow() throws {
        let json = """
        {
          "layout": "splits",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}],
          "layout_state": {"pairs": {"one": 1, "two": 2}},
          "windows": [
            {"id": 1, "columns": 80, "lines": 40, "is_focused": false},
            {"id": 2, "columns": 80, "lines": 40, "is_focused": true}
          ]
        }
        """
        let primary = KittyLayout.primaryWindow(inTab: try kittyTab(from: json))
        XCTAssertEqual(primary?.id, 2)
        assertKittyRect(primary?.normalizedRect, equals: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
    }

    func testStackAndOverlayWindowsUseFullRect() throws {
        let stackJSON = """
        {
          "layout": "stack",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}],
          "windows": [
            {"id": 1, "columns": 120, "lines": 60, "is_active": false, "is_focused": false},
            {"id": 2, "columns": 80, "lines": 40, "is_active": true, "is_focused": true}
          ]
        }
        """
        let stackPrimary = KittyLayout.primaryWindow(inTab: try kittyTab(from: stackJSON))
        XCTAssertEqual(stackPrimary?.id, 2)
        assertKittyRect(stackPrimary?.normalizedRect, equals: CGRect(x: 0, y: 0, width: 1, height: 1))

        let overlayJSON = """
        {
          "layout": "splits",
          "groups": [{"id": 1, "windows": [1, 9]}],
          "windows": [
            {"id": 1, "columns": 100, "lines": 40, "is_active": false, "is_focused": false},
            {"id": 9, "columns": 100, "lines": 40, "is_active": true, "is_focused": true}
          ]
        }
        """
        let overlayPrimary = KittyLayout.primaryWindow(inTab: try kittyTab(from: overlayJSON))
        XCTAssertEqual(overlayPrimary?.id, 9)
        assertKittyRect(overlayPrimary?.normalizedRect, equals: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

final class KittyLayoutStandardTests: XCTestCase {
    func testHorizontalAndVerticalLayoutsApplyBiasedMap() throws {
        let horizontalJSON = """
        {
          "layout": "horizontal",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}],
          "layout_state": {"biased_map": {"0": 0.25}},
          "windows": [
            {"id": 1, "columns": 150, "lines": 40},
            {"id": 2, "columns": 50, "lines": 40}
          ]
        }
        """
        let horizVisible = try XCTUnwrap(KittyLayout.visibleWindows(inTab: try kittyTab(from: horizontalJSON)))
        assertKittyRect(horizVisible[0].normalizedRect, equals: CGRect(x: 0, y: 0, width: 0.75, height: 1))
        assertKittyRect(horizVisible[1].normalizedRect, equals: CGRect(x: 0.75, y: 0, width: 0.25, height: 1))

        let verticalJSON = """
        {
          "layout": "vertical",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}],
          "windows": [
            {"id": 1, "columns": 100, "lines": 20},
            {"id": 2, "columns": 100, "lines": 20}
          ]
        }
        """
        let vertVisible = try XCTUnwrap(KittyLayout.visibleWindows(inTab: try kittyTab(from: verticalJSON)))
        assertKittyRect(vertVisible[0].normalizedRect, equals: CGRect(x: 0, y: 0, width: 1, height: 0.5))
        assertKittyRect(vertVisible[1].normalizedRect, equals: CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
    }

    func testTallAndFatLayoutsWithMirroredAndMultipleFullSize() throws {
        let tallJSON = """
        {
          "layout": "tall",
          "layout_opts": {"bias": 60, "full_size": 2, "mirrored": "y"},
          "groups": [
            {"id": 1, "windows": [1]}, {"id": 2, "windows": [2]},
            {"id": 3, "windows": [3]}, {"id": 4, "windows": [4]}
          ],
          "layout_state": {"main_bias": [0.7, 0.3], "biased_map": {}},
          "windows": [
            {"id": 1, "columns": 70, "lines": 40},
            {"id": 2, "columns": 70, "lines": 40},
            {"id": 3, "columns": 60, "lines": 20},
            {"id": 4, "columns": 60, "lines": 20}
          ]
        }
        """
        let tallVisible = try XCTUnwrap(KittyLayout.visibleWindows(inTab: try kittyTab(from: tallJSON)))
        assertKittyRect(tallVisible[0].normalizedRect, equals: CGRect(x: 0.3, y: 0, width: 0.35, height: 1))
        assertKittyRect(tallVisible[1].normalizedRect, equals: CGRect(x: 0.65, y: 0, width: 0.35, height: 1))
        assertKittyRect(tallVisible[2].normalizedRect, equals: CGRect(x: 0, y: 0, width: 0.3, height: 0.5))
        assertKittyRect(tallVisible[3].normalizedRect, equals: CGRect(x: 0, y: 0.5, width: 0.3, height: 0.5))

        let fatJSON = """
        {
          "layout": "fat",
          "layout_opts": {"bias": 60, "full_size": 1, "mirrored": "n"},
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}, {"id": 3, "windows": [3]}],
          "windows": [
            {"id": 1, "columns": 120, "lines": 30},
            {"id": 2, "columns": 60, "lines": 20},
            {"id": 3, "columns": 60, "lines": 20}
          ]
        }
        """
        let fatVisible = try XCTUnwrap(KittyLayout.visibleWindows(inTab: try kittyTab(from: fatJSON)))
        assertKittyRect(fatVisible[0].normalizedRect, equals: CGRect(x: 0, y: 0, width: 1, height: 0.6))
        assertKittyRect(fatVisible[1].normalizedRect, equals: CGRect(x: 0, y: 0.6, width: 0.5, height: 0.4))
        assertKittyRect(fatVisible[2].normalizedRect, equals: CGRect(x: 0.5, y: 0.6, width: 0.5, height: 0.4))
    }

    func testGridLayoutPlacesThreeAndFiveWindows() throws {
        let threeJSON = """
        {
          "layout": "grid",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}, {"id": 3, "windows": [3]}],
          "windows": [
            {"id": 1, "columns": 60, "lines": 40},
            {"id": 2, "columns": 60, "lines": 20},
            {"id": 3, "columns": 60, "lines": 20}
          ]
        }
        """
        let three = try XCTUnwrap(KittyLayout.visibleWindows(inTab: try kittyTab(from: threeJSON)))
        assertKittyRect(three[0].normalizedRect, equals: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        assertKittyRect(three[1].normalizedRect, equals: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        assertKittyRect(three[2].normalizedRect, equals: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))

        let fiveJSON = """
        {
          "layout": "grid",
          "groups": [
            {"id": 1, "windows": [1]}, {"id": 2, "windows": [2]},
            {"id": 3, "windows": [3]}, {"id": 4, "windows": [4]}, {"id": 5, "windows": [5]}
          ],
          "windows": [
            {"id": 1, "columns": 50, "lines": 25}, {"id": 2, "columns": 50, "lines": 25},
            {"id": 3, "columns": 50, "lines": 16}, {"id": 4, "columns": 50, "lines": 16},
            {"id": 5, "columns": 50, "lines": 16}
          ]
        }
        """
        let five = try XCTUnwrap(KittyLayout.visibleWindows(inTab: try kittyTab(from: fiveJSON)))
        assertKittyRect(five[0].normalizedRect, equals: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        assertKittyRect(five[2].normalizedRect, equals: CGRect(x: 0.5, y: 0, width: 0.5, height: 1.0 / 3.0))
        assertKittyRect(five[4].normalizedRect, equals: CGRect(x: 0.5, y: 2.0 / 3.0, width: 0.5, height: 1.0 / 3.0))
    }

    func testUnknownOrMissingLayoutWithMultipleWindowsReturnsNil() throws {
        let missing = try kittyTab(from: """
        {
          "windows": [
            {"id": 1, "columns": 80, "lines": 40},
            {"id": 2, "columns": 40, "lines": 40}
          ]
        }
        """)
        XCTAssertNil(KittyLayout.primaryWindow(inTab: missing))

        let unknown = try kittyTab(from: """
        {
          "layout": "custom_unknown",
          "groups": [{"id": 1, "windows": [1]}, {"id": 2, "windows": [2]}],
          "windows": [
            {"id": 1, "columns": 80, "lines": 40},
            {"id": 2, "columns": 40, "lines": 40}
          ]
        }
        """)
        XCTAssertNil(KittyLayout.primaryWindow(inTab: unknown))
    }

    func testSlotFrameMapsNormalizedRectOntoTextArea() {
        let textArea = CGRect(x: 100, y: 40, width: 1200, height: 800)
        let slot = KittyLayout.slotFrame(of: CGRect(x: 0.25, y: 0.5, width: 0.75, height: 0.5), in: textArea)
        XCTAssertEqual(slot, CGRect(x: 400, y: 440, width: 900, height: 400))
    }
}
