import Darwin
import Foundation
import os.log

private let log = Logger(subsystem: "keymonster", category: "editor")

/// The environment a user's shell would have, read by asking their login shell
/// to print it. A menu bar app launched by Finder or at login inherits none of
/// the user's profile — no Homebrew `PATH`, no `$EDITOR` — and the profile is
/// written in whichever shell they chose (zsh, fish, bash…), so the only
/// shell-agnostic way to learn what it sets is to run it.
enum LoginShellEnvironment {
    private static let sentinel = Data("__KM_ENV__".utf8)
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedValue: [String: String]?

    /// The user's login shell from the account record, not `$SHELL` — the app's
    /// own environment may not carry it. Thread-safe via `getpwuid_r`.
    static func userShell() -> String {
        let bufferSize = max(Int(sysconf(_SC_GETPW_R_SIZE_MAX)), 1024)
        var buffer = [CChar](repeating: 0, count: bufferSize)
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        if getpwuid_r(getuid(), &pwd, &buffer, buffer.count, &result) == 0,
           let shell = result?.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return "/bin/zsh"
    }

    /// Cached login-shell environment, populated on first successful load.
    /// Failures or timeouts are never cached, so transient errors recover on
    /// the next call.
    static func cached() -> [String: String] {
        cacheLock.lock()
        if let existing = cachedValue {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let loaded = loadWithStatus()
        if loaded.succeeded {
            cacheLock.lock()
            if cachedValue == nil {
                cachedValue = loaded.environment
            }
            let result = cachedValue ?? loaded.environment
            cacheLock.unlock()
            return result
        }
        return loaded.environment
    }

    static func resetCache() {
        cacheLock.lock()
        cachedValue = nil
        cacheLock.unlock()
    }

    /// Blocking: runs the login shell and waits for it, so call it off the main
    /// thread. `env -0` separates entries with NUL rather than newline, so values
    /// containing newlines survive; a NUL-framed sentinel separates profile
    /// stdout chatter from the environment dump. If the shell hangs it is
    /// killed after `timeout` and the app's own environment is returned.
    static func load(shell: String = userShell(), timeout: TimeInterval = 5) -> [String: String] {
        loadWithStatus(shell: shell, timeout: timeout).environment
    }

    static func loadWithStatus(
        shell: String = userShell(), timeout: TimeInterval = 5
    ) -> (environment: [String: String], succeeded: Bool) {
        let fallback = ProcessInfo.processInfo.environment
        // csh/tcsh reject `-l -c` combined; fall back to zsh so login env still loads.
        let baseName = URL(fileURLWithPath: shell).lastPathComponent
        let effectiveShell = (baseName == "csh" || baseName == "tcsh") ? "/bin/zsh" : shell

        let output: Subprocess.Output
        do {
            output = try Subprocess.run(
                URL(fileURLWithPath: effectiveShell),
                arguments: ["-l", "-c", "printf '\\0__KM_ENV__\\0'; exec /usr/bin/env -0"],
                timeout: timeout,
                captureStdout: true,
                captureStderr: false
            )
        } catch {
            log.error("login shell \(effectiveShell, privacy: .public) failed to launch: \(error)")
            return (fallback, false)
        }

        if output.timedOut {
            log.error("login shell \(effectiveShell, privacy: .public) took over \(timeout)s; killed")
            return (fallback, false)
        }

        let parsed = parse(output.stdout)
        guard output.status == 0, !parsed.isEmpty else {
            log.error("login shell \(effectiveShell, privacy: .public) exited \(output.status); using app environment")
            return (fallback, false)
        }
        return (fallback.merging(parsed) { _, login in login }, true)
    }

    /// Parses `env -0` output: NUL-separated `NAME=value` entries. If the
    /// `__KM_ENV__` sentinel is present, everything up to and including it is
    /// discarded; otherwise any leading newline-terminated chatter before a
    /// variable name is stripped.
    static func parse(_ data: Data) -> [String: String] {
        var chunks = data.split(separator: 0, omittingEmptySubsequences: false)[...]
        if let sentinelIndex = chunks.firstIndex(where: { $0 == sentinel }) {
            chunks = chunks[chunks.index(after: sentinelIndex)...]
        }

        var result: [String: String] = [:]
        for entry in chunks {
            guard let text = String(data: entry, encoding: .utf8),
                  let separator = text.firstIndex(of: "=") else { continue }
            var name = String(text[..<separator])
            if let lastNewline = name.lastIndex(where: { $0 == "\n" || $0 == "\r" }) {
                name = String(name[name.index(after: lastNewline)...])
            }
            guard !name.isEmpty else { continue }
            result[name] = String(text[text.index(after: separator)...])
        }
        return result
    }
}
