import XCTest
@testable import keymonster

@MainActor
final class ScriptLogTests: XCTestCase {
    private var fileURL: URL!

    override func setUp() {
        super.setUp()
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("keymonster-scriptlog-tests-\(UUID().uuidString)")
            .appendingPathComponent("scripts.log")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        fileURL = nil
        super.tearDown()
    }

    func testRecordPublishesLastFailure() {
        let log = ScriptLog(fileURL: fileURL)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        log.record(script: "backup.sh", detail: "exited 1: disk full", date: date)

        XCTAssertEqual(
            log.lastFailure,
            ScriptLog.Failure(script: "backup.sh", detail: "exited 1: disk full", date: date)
        )
        XCTAssertEqual(log.lastFailure(for: .script), log.lastFailure)
    }

    func testFailuresAreScopedBySource() {
        let log = ScriptLog(fileURL: fileURL)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        log.record(script: "Edit in Editor", detail: "editor crashed", source: .externalEditor, date: date)
        log.record(script: "backup.sh", detail: "exited 1", source: .script, date: date)

        XCTAssertEqual(log.lastFailure(for: .externalEditor)?.detail, "editor crashed")
        XCTAssertEqual(log.lastFailure(for: .script)?.detail, "exited 1")
        XCTAssertNil(log.lastFailure(for: .bookmarks))
    }

    func testRecordAppendsTimestampedLinesAndSanitizesNewlines() throws {
        let log = ScriptLog(fileURL: fileURL)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        log.record(script: "a.sh", detail: "exited 1\nline 2\r\nline 3", date: date)
        log.record(script: "b.scpt", detail: "failed to launch", date: date)
        log.flush()

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(contents, """
        2023-11-14T22:13:20Z a.sh: exited 1 line 2 line 3
        2023-11-14T22:13:20Z b.scpt: failed to launch

        """)
    }

    func testRotatesLogFileWhenExceedingMaxBytes() throws {
        let log = ScriptLog(fileURL: fileURL, maxLogBytes: 120, retainedLogBytes: 60)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<10 {
            log.record(script: "s.sh", detail: "failure number \(index) padding text", date: date)
        }
        log.flush()

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertLessThanOrEqual(contents.utf8.count, 160)
        XCTAssertTrue(contents.contains("failure number 9"))
        XCTAssertFalse(contents.contains("failure number 0"))
    }

    func testStartsWithNoFailure() {
        XCTAssertNil(ScriptLog(fileURL: fileURL).lastFailure)
    }
}
