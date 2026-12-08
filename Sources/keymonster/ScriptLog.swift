import AppKit
import Foundation

/// Records script, editor, and bookmark-edit failures to a bounded plain-text log
/// file off the main thread and publishes the most recent failure per feature so
/// each Settings tab surfaces only its own errors.
@MainActor
final class ScriptLog: ObservableObject {
    static let shared = ScriptLog()

    enum Source: String, Hashable, Sendable {
        case script
        case externalEditor
        case bookmarks
    }

    struct Failure: Equatable {
        let script: String
        let detail: String
        let date: Date
    }

    /// The most recent failure across any source this session.
    @Published private(set) var lastFailure: Failure?
    /// The most recent failure per feature source.
    @Published private(set) var lastFailures: [Source: Failure] = [:]

    let fileURL: URL
    private let maxLogBytes: Int
    private let retainedLogBytes: Int
    private let writeQueue = DispatchQueue(label: "keymonster.scriptlog.write", qos: .utility)

    init(
        fileURL: URL = ScriptLog.defaultURL(),
        maxLogBytes: Int = 512 * 1024,
        retainedLogBytes: Int = 256 * 1024
    ) {
        self.fileURL = fileURL
        self.maxLogBytes = max(1, maxLogBytes)
        self.retainedLogBytes = max(1, min(retainedLogBytes, self.maxLogBytes))
    }

    /// ~/Library/Logs/keymonster/scripts.log
    static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/keymonster/scripts.log")
    }

    func lastFailure(for source: Source) -> Failure? {
        lastFailures[source]
    }

    func record(
        script: String,
        detail: String,
        source: Source = .script,
        date: Date = Date()
    ) {
        let failure = Failure(script: script, detail: detail, date: date)
        lastFailure = failure
        lastFailures[source] = failure
        let cleanScript = Self.sanitizeLine(script)
        let cleanDetail = Self.sanitizeLine(detail)
        let line = "\(date.ISO8601Format()) \(cleanScript): \(cleanDetail)\n"
        let url = fileURL
        let maxBytes = maxLogBytes
        let retainedBytes = retainedLogBytes
        writeQueue.async {
            Self.append(line: line, to: url, maxBytes: maxBytes, retainedBytes: retainedBytes)
        }
    }

    func flush() {
        writeQueue.sync {}
    }

    func open() {
        NSWorkspace.shared.open(fileURL)
    }

    private static func sanitizeLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    nonisolated private static func append(
        line: String, to fileURL: URL, maxBytes: Int, retainedBytes: Int
    ) {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if !fileManager.fileExists(atPath: fileURL.path) {
            fileManager.createFile(atPath: fileURL.path, contents: nil)
        }
        rotateIfNeeded(at: fileURL, maxBytes: maxBytes, retainedBytes: retainedBytes)
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    nonisolated private static func rotateIfNeeded(
        at fileURL: URL, maxBytes: Int, retainedBytes: Int
    ) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size > maxBytes,
              let data = try? Data(contentsOf: fileURL),
              data.count > retainedBytes else {
            return
        }
        var sliceStart = data.count - retainedBytes
        if let newlineIndex = data[sliceStart...].firstIndex(of: 0x0A) {
            let afterNewline = newlineIndex + 1
            if afterNewline < data.count {
                sliceStart = afterNewline
            }
        }
        let trimmed = Data(data[sliceStart...])
        try? trimmed.write(to: fileURL, options: .atomic)
    }
}
