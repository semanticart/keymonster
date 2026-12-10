import Foundation

/// Something in the screen text that reads like a file path, before anyone has
/// checked it names a real file.
struct TerminalPathCandidate: Equatable {
    /// As printed: may be relative or start with `~`.
    let text: String
    let line: Int?
    let column: Int?
    let spans: [CellSpan]

    /// Exact path string as printed on screen, including any `:line[:column]` suffix.
    var printedText: String {
        FileTarget.formatLocation(text, line: line, column: column)
    }
}

extension TerminalLinks {
    /// Paths with at least one slash (`/etc/hosts`, `~/x`, `./a`, `src/a.swift`)
    /// or a bare `name.ext`, each with an optional `:line[:column]` tail as
    /// compilers, grep, and test runners print. Deliberately greedy: callers
    /// confirm candidates against the file system, which is what keeps prose
    /// like "and/or" or "e.g." from being hinted.
    private static let pathPattern = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: "(?<![\\w:/~.\\-@])"
            + "((?:(?:~|\\.{1,2}|[\\w@+-][\\w.@+-]*)?(?:/[\\w.@+%~=,#-]+)+/?"
            + "|[\\w@+-][\\w.@+-]*\\.[A-Za-z0-9]{1,8}))"
            + "(?::(\\d+)(?::(\\d+))?)?"
    )

    /// Path-like text on screen. Hyperlink labels are skipped (they're already
    /// links), and the lookbehind keeps the tail of a URL from matching.
    static func findPaths(inANSI text: String, columns: Int) -> [TerminalPathCandidate] {
        findPaths(in: layout(inANSI: text, columns: columns))
    }

    static func findPaths(in layout: Layout) -> [TerminalPathCandidate] {
        guard layout.columns > 0 else { return [] }
        let whole = NSRange(location: 0, length: layout.haystack.utf16.count)
        return pathPattern.matches(in: layout.haystack, range: whole).compactMap { match in
            guard let range = Range(match.range(at: 1), in: layout.haystack) else { return nil }
            var path = String(layout.haystack[range])
            // A sentence's full stop or comma rides along on the last segment.
            while let last = path.last, ".,;".contains(last), match.range(at: 2).location == NSNotFound {
                path.removeLast()
            }
            guard !path.isEmpty else { return nil }
            func number(_ group: Int) -> Int? {
                guard let range = Range(match.range(at: group), in: layout.haystack) else { return nil }
                return Int(layout.haystack[range])
            }
            var end = match.range(at: 1).location + path.utf16.count
            if match.range(at: 2).location != NSNotFound {
                end = match.range.location + match.range.length
            }
            let matchedSpans = layout.spans(forUTF16Start: match.range.location, end: end)
            guard !matchedSpans.isEmpty else { return nil }
            return TerminalPathCandidate(
                text: path, line: number(2), column: number(3), spans: matchedSpans
            )
        }
    }
}

/// Turns printed path text into an absolute path that exists. Pure: the file
/// system is a closure.
enum TerminalPathResolver {
    static func resolve(
        _ text: String, cwd: String?, home: String, exists: (String) -> Bool
    ) -> String? {
        let expanded: String
        if text == "~" || text.hasPrefix("~/") {
            expanded = home + text.dropFirst()
        } else if text.hasPrefix("/") {
            expanded = text
        } else if let cwd {
            expanded = cwd + "/" + text
        } else {
            return nil
        }
        let path = (expanded as NSString).standardizingPath
        return exists(path) ? path : nil
    }
}
