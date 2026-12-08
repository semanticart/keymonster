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

    /// Thread-safe bounded byte buffer for draining a child pipe via a
    /// `DispatchSourceRead`. Excess bytes beyond `limit` are still read and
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
        let source: DispatchSourceRead
        let queue: DispatchQueue
        let leftGroup: AtomicFlag
    }

    private struct WaitContext {
        let process: Process
        let processGroup: DispatchGroup
        let pipesGroup: DispatchGroup
        let terminated: AtomicFlag
        let captures: [PipeCapture]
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

        let processGroup = DispatchGroup()
        let pipesGroup = DispatchGroup()
        let stdoutBuffer = BoundedBuffer(limit: maxStdoutBytes)
        let stderrBuffer = BoundedBuffer(limit: maxStderrBytes)
        var captures: [PipeCapture] = []

        if let capture = configureStream(
            enabled: captureStdout, buffer: stdoutBuffer, group: pipesGroup,
            assign: { process.standardOutput = $0 }
        ) {
            captures.append(capture)
        }
        if let capture = configureStream(
            enabled: captureStderr, buffer: stderrBuffer, group: pipesGroup,
            assign: { process.standardError = $0 }
        ) {
            captures.append(capture)
        }

        let terminated = AtomicFlag()
        processGroup.enter()
        process.terminationHandler = { _ in
            if terminated.testAndSet() { processGroup.leave() }
        }

        do {
            try process.run()
        } catch {
            closeCaptures(captures)
            _ = pipesGroup.wait(timeout: .now() + 0.15)
            if terminated.testAndSet() { processGroup.leave() }
            throw error
        }

        let context = WaitContext(
            process: process, processGroup: processGroup, pipesGroup: pipesGroup,
            terminated: terminated, captures: captures
        )
        let timedOut = waitForCompletion(context, timeout: timeout)
        return Output(
            status: timedOut ? -1 : process.terminationStatus,
            stdout: stdoutBuffer.data,
            stderr: stderrBuffer.data,
            timedOut: timedOut
        )
    }

    private static func configureStream(
        enabled: Bool,
        buffer: BoundedBuffer,
        group: DispatchGroup,
        assign: (Any) -> Void
    ) -> PipeCapture? {
        guard enabled else {
            assign(FileHandle.nullDevice)
            return nil
        }
        let pipe = Pipe()
        assign(pipe)
        return attachReader(pipe: pipe, buffer: buffer, group: group)
    }

    private static func attachReader(
        pipe: Pipe, buffer: BoundedBuffer, group: DispatchGroup
    ) -> PipeCapture {
        let handle = pipe.fileHandleForReading
        let fileDescriptor = handle.fileDescriptor
        let flags = fcntl(fileDescriptor, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        }

        let queue = DispatchQueue(label: "keymonster.subprocess.pipe", qos: .utility)
        let source = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: queue)
        let leftGroup = AtomicFlag()
        group.enter()

        source.setEventHandler {
            drainPipe(fileDescriptor: fileDescriptor, source: source, buffer: buffer)
        }

        // Because event and cancel handlers share one serial queue, read() and
        // close() are strictly serialized and never race.
        source.setCancelHandler {
            try? handle.close()
            if leftGroup.testAndSet() {
                group.leave()
            }
        }

        source.resume()
        return PipeCapture(source: source, queue: queue, leftGroup: leftGroup)
    }

    private static func drainPipe(
        fileDescriptor: Int32, source: DispatchSourceRead, buffer: BoundedBuffer
    ) {
        var readBuffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = readBuffer.withUnsafeMutableBytes { raw in
                Darwin.read(fileDescriptor, raw.baseAddress, raw.count)
            }
            if count > 0 {
                buffer.append(Data(readBuffer.prefix(count)))
            } else if count == 0 {
                source.cancel()
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            } else {
                source.cancel()
                return
            }
        }
    }

    private static func closeCaptures(_ captures: [PipeCapture]) {
        for capture in captures {
            capture.source.cancel()
        }
    }

    private static func waitForCompletion(_ context: WaitContext, timeout: TimeInterval?) -> Bool {
        let finishedInTime = waitForExit(context.processGroup, timeout: timeout)
        if finishedInTime {
            // Drain buffered bytes, but don't hang if a detached grandchild inherited a pipe.
            if context.pipesGroup.wait(timeout: .now() + 0.15) == .timedOut {
                closeCaptures(context.captures)
                _ = context.pipesGroup.wait(timeout: .now() + 0.15)
            }
            return false
        }

        terminateProcessTree(context)
        closeCaptures(context.captures)
        _ = context.pipesGroup.wait(timeout: .now() + 0.15)
        if context.terminated.testAndSet() {
            context.processGroup.leave()
        }
        return true
    }

    private static func waitForExit(_ group: DispatchGroup, timeout: TimeInterval?) -> Bool {
        guard let timeout else {
            group.wait()
            return true
        }
        return group.wait(timeout: .now() + max(0, timeout)) == .success
    }

    private static func terminateProcessTree(_ context: WaitContext) {
        let pid = context.process.processIdentifier
        let tree = pid > 0 ? processTree(rootedAt: pid) : []
        if !context.terminated.isSet {
            for target in tree.reversed() { kill(target, SIGTERM) }
        }
        guard context.processGroup.wait(timeout: .now() + 0.15) == .timedOut else { return }
        if !context.terminated.isSet {
            for target in tree.reversed() { kill(target, SIGKILL) }
            if pid > 0 {
                for target in processTree(rootedAt: pid).reversed() { kill(target, SIGKILL) }
            }
        }
        _ = context.processGroup.wait(timeout: .now() + 0.15)
    }

    private static func processTree(rootedAt root: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var visited: Set<pid_t> = []
        var stack: [pid_t] = [root]
        while let current = stack.popLast() {
            guard visited.insert(current).inserted else { continue }
            result.append(current)
            for child in directChildren(of: current) where !visited.contains(child) {
                stack.append(child)
            }
        }
        return result
    }

    private static func directChildren(of pid: pid_t) -> [pid_t] {
        let byteCount = proc_listchildpids(pid, nil, 0)
        guard byteCount > 0 else { return [] }
        let capacity = Int(byteCount) / MemoryLayout<pid_t>.stride + 16
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualBytes = pids.withUnsafeMutableBytes { raw in
            proc_listchildpids(pid, raw.baseAddress, Int32(raw.count))
        }
        guard actualBytes > 0 else { return [] }
        let count = min(pids.count, Int(actualBytes) / MemoryLayout<pid_t>.stride)
        return pids.prefix(count).filter { $0 > 0 }
    }
}
