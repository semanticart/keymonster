import XCTest
@testable import keymonster

final class SubprocessTests: XCTestCase {
    func testCapturesStdoutAndStderrConcurrentlyWithoutDeadlock() throws {
        // Write > 128 KB to both stdout and stderr — larger than typical pipe buffers.
        let output = try Subprocess.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: [
                "-c",
                "yes stdout_line | head -n 12000; (yes stderr_line | head -n 12000) 1>&2"
            ],
            timeout: 5,
            captureStdout: true,
            captureStderr: true,
            maxStdoutBytes: 256 * 1024,
            maxStderrBytes: 1024
        )
        XCTAssertFalse(output.timedOut)
        XCTAssertEqual(output.status, 0)
        XCTAssertGreaterThan(output.stdout.count, 64 * 1024)
        XCTAssertEqual(output.stderr.count, 1024)
    }

    func testTimeoutEscalatesToSigkillWhenTermIsIgnored() throws {
        let start = Date()
        let output = try Subprocess.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "trap '' TERM; sleep 30"],
            timeout: 0.2
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue(output.timedOut)
        XCTAssertLessThan(elapsed, 2.0)
    }

    func testBackgroundGrandchildInheritingPipeDoesNotHangAfterParentExits() throws {
        let start = Date()
        let output = try Subprocess.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo ready; (sleep 5) &"],
            timeout: 5,
            captureStdout: true,
            captureStderr: true
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(output.timedOut)
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(String(data: output.stdout, encoding: .utf8), "ready\n")
        XCTAssertLessThan(elapsed, 2.0)
    }

    func testMissingExecutableThrows() {
        XCTAssertThrowsError(try Subprocess.run(
            URL(fileURLWithPath: "/nonexistent/binary/keymonster"),
            arguments: []
        ))
    }
}
