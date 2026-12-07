import Darwin
import Foundation

/// Runs short-lived or background subprocesses with concurrent bounded pipe
/// draining and `SIGTERM` → `SIGKILL` timeout escalation so callers never hang
/// on full pipes or stubborn processes.
enum Subprocess {
    struct Output: Equatable, Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
    }

    /// Thread-safe bounded byte buffer for draining a child pipe via
    /// `readabilityHandler`. Excess bytes beyond `limit` are still read and
    /// discarded so the child never blocks on a full pipe buffer.
    private final class BoundedBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var storage = Data()

        init(limit: Int) {
            self.limit = max(0, limit)
        }

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            let remaining = limit - storage.count
            if remaining > 0 {
                storage.append(chunk.prefix(remaining))
            }
            lock.unlock()
        }

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        /// Sets the flag and returns whether this call flipped it from false to true.
        func testAndSet() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if value { return false }
            value = true
            return true
        }
    }

    private struct PipeCapture {
        let handle: FileHandle
        let leftGroup: AtomicFlag
    }

    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeout: TimeInterval? = nil,
        captureStdout: Bool = true,
        captureStderr: Bool = true,
        maxStdoutBytes: Int = 4 * 1024 * 1024,
        maxStderrBytes: Int = 64 * 1024
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardInput = FileHandle.nullDevice

        let group = DispatchGroup()
        var captures: [PipeCapture] = []

        let stdoutBuffer = BoundedBuffer(limit: maxStdoutBytes)
        if captureStdout {
            let pipe = Pipe()
            process.standardOutput = pipe
            captures.append(attachReader(pipe: pipe, buffer: stdoutBuffer, group: group))
        } else {
            process.standardOutput = FileHandle.nullDevice
        }

        let stderrBuffer = BoundedBuffer(limit: maxStderrBytes)
        if captureStderr {
            let pipe = Pipe()
            process.standardError = pipe
            captures.append(attachReader(pipe: pipe, buffer: stderrBuffer, group: group))
        } else {
            process.standardError = FileHandle.nullDevice
        }

        let terminated = AtomicFlag()
        group.enter()
        process.terminationHandler = { _ in
            if terminated.testAndSet() {
                group.leave()
            }
        }

        do {
            try process.run()
        } catch {
            closeCaptures(captures, group: group)
            if terminated.testAndSet() {
                group.leave()
            }
            throw error
        }

        let timedOut = waitForCompletion(
            process: process, group: group, terminated: terminated, captures: captures, timeout: timeout
        )
        let status: Int32 = timedOut ? -1 : process.terminationStatus
        return Output(
            status: status,
            stdout: stdoutBuffer.data,
            stderr: stderrBuffer.data,
            timedOut: timedOut
        )
    }

    private static func attachReader(
        pipe: Pipe, buffer: BoundedBuffer, group: DispatchGroup
    ) -> PipeCapture {
        let handle = pipe.fileHandleForReading
        let leftGroup = AtomicFlag()
        group.enter()
        handle.readabilityHandler = { fileHandle in
            let chunk = fileHandle.availableData
            if chunk.isEmpty {
                fileHandle.readabilityHandler = nil
                if leftGroup.testAndSet() {
                    group.leave()
                }
            } else {
                buffer.append(chunk)
            }
        }
        return PipeCapture(handle: handle, leftGroup: leftGroup)
    }

    private static func closeCaptures(_ captures: [PipeCapture], group: DispatchGroup) {
        for capture in captures {
            capture.handle.readabilityHandler = nil
            try? capture.handle.close()
            if capture.leftGroup.testAndSet() {
                group.leave()
            }
        }
    }

    private static func waitForCompletion(
        process: Process,
        group: DispatchGroup,
        terminated: AtomicFlag,
        captures: [PipeCapture],
        timeout: TimeInterval?
    ) -> Bool {
        guard let timeout else {
            group.wait()
            return false
        }
        if group.wait(timeout: .now() + max(0, timeout)) == .success {
            return false
        }
        let pid = process.processIdentifier
        if !terminated.isSet, pid > 0 {
            kill(pid, SIGTERM)
        }
        if group.wait(timeout: .now() + 0.15) == .timedOut {
            if !terminated.isSet, pid > 0 {
                kill(pid, SIGKILL)
            }
            _ = group.wait(timeout: .now() + 0.15)
        }
        closeCaptures(captures, group: group)
        if terminated.testAndSet() {
            group.leave()
        }
        return true
    }
}
