import Foundation

/// A `! command` on a terminal's screen, located on the cell grid.
struct BangSuggestion: Equatable {
    let target: BangTarget
    /// From the `!` to the end of the command, on its first row.
    let span: CellSpan
}

/// Finds the `! command` lines Claude Code suggests running, so hint mode can
/// type one into the input box. Only text above an input box counts: without
/// one there is nowhere to type, and whatever is already typed in it isn't a
/// suggestion. Pure, apart from the injected runners that do the typing.
enum BangSuggestions {
    /// The part of the grid one session is drawn in: a tmux pane, or all of it.
    struct Region: Equatable {
        let columns: Range<Int>
        let rows: Range<Int>
        var paneID: String?
    }

    static func regions(of panes: [TmuxPanes.Pane]) -> [Region] {
        TmuxPanes.visible(panes).map { pane in
            let top = pane.top + pane.rowOffset
            return Region(columns: pane.left..<(pane.left + pane.width),
                          rows: top..<(top + pane.height), paneID: pane.id)
        }
    }

    static func find(inANSI text: String, columns: Int, regions: [Region]) -> [BangSuggestion] {
        find(in: TerminalLinks.layout(inANSI: text, columns: columns), regions: regions)
    }

    static func find(in layout: TerminalLinks.Layout, regions: [Region]) -> [BangSuggestion] {
        let rows = TerminalLinks.rows(in: layout)
        return regions.flatMap { find(in: rows, region: $0) }
    }

    // MARK: - Parsing

    private static func pattern(_ source: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: source) // swiftlint:disable:this force_try
    }

    /// A line that is a suggestion: indent, then `! command`.
    private static let wholeLine = pattern("^\\s*(!\\s+(\\S.*))$")
    private static let inline = pattern("`(!\\s+([^`]+))`")
    /// A `!` that could open a suggestion in the middle of a line; its color
    /// decides whether it does.
    private static let midLine = pattern("(?<=\\s)!(?=\\s)")
    private static let stopsContinuation = pattern("^\\s*(!\\s|[-*•]\\s|\\d+\\.\\s)")

    /// A region's row as text, remembering which column each character is in.
    private struct Line {
        var text = ""
        var columns: [Int] = []  // per UTF-16 unit of `text`
        var colors: [String?] = []  // likewise

        var indent: Int { text.prefix(while: \.isWhitespace).count }
        var isBlank: Bool { text.allSatisfy(\.isWhitespace) }
        /// An edge of Claude Code's input box; the top one may carry a title.
        var isRule: Bool { text.count > 20 && text.hasPrefix("──────────") && text.hasSuffix("─") }

        init(row: [ScreenCell], columns range: Range<Int>) {
            for column in range.clamped(to: 0..<row.count) {
                let cell = row[column]
                text += cell.text
                columns += Array(repeating: column, count: cell.text.utf16.count)
                colors += Array(repeating: cell.color, count: cell.text.utf16.count)
            }
            while text.last?.isWhitespace == true {
                let length = String(text.removeLast()).utf16.count
                columns.removeLast(length)
                colors.removeLast(length)
            }
        }

        /// Where the run of `color` starting at `start` ends.
        func end(ofRun color: String?, from start: Int) -> Int {
            colors[start...].firstIndex { $0 != color } ?? colors.count
        }

        /// Whether the character before `offset`, spaces aside, is another color.
        func changesColor(at offset: Int) -> Bool {
            let before = (text as NSString).substring(to: offset)
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return true }
            let last = before.utf16.count - before.reversed().prefix(while: \.isWhitespace).count - 1
            return colors[last] != colors[offset]
        }
    }

    private static func find(in rows: [[ScreenCell]], region: Region) -> [BangSuggestion] {
        let visible = region.rows.clamped(to: 0..<rows.count)
        let lines = visible.map { Line(row: rows[$0], columns: region.columns) }
        let rules = lines.indices.filter { lines[$0].isRule }
        guard rules.count >= 2 else { return [] }
        let transcript = Array(lines[..<rules[rules.count - 2]])

        return transcript.indices.flatMap { index in
            found(on: index, of: transcript).map { match in
                let line = transcript[index]
                let span = CellSpan(
                    row: visible.lowerBound + index,
                    startColumn: line.columns[match.range.lowerBound],
                    endColumn: line.columns[match.range.upperBound - 1] + 1
                )
                let target = BangTarget(command: match.command, paneID: region.paneID)
                return BangSuggestion(target: target, span: span)
            }
        }
    }

    private struct Match {
        let command: String
        /// UTF-16 offsets on the line, from the `!` on.
        let range: Range<Int>
    }

    private static func found(on index: Int, of lines: [Line]) -> [Match] {
        let line = lines[index]
        if let whole = matches(wholeLine, in: line.text).first {
            let start = whole.range(at: 1).location
            // Inline code can open a line of prose: its color ends where the
            // default text resumes.
            if let inline = colored(at: start, on: index, of: lines),
               inline.range.upperBound < line.colors.count, line.colors[inline.range.upperBound] == nil {
                return [inline]
            }
            let command = (line.text as NSString).substring(with: whole.range(at: 2))
            return [Match(command: command + continuation(of: index, in: lines),
                          range: start..<line.colors.count)]
        }
        let quoted = matches(inline, in: line.text).map { match in
            Match(command: (line.text as NSString).substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespaces),
                  range: Range(match.range(at: 1))!)
        }
        return quoted + matches(midLine, in: line.text).compactMap { match in
            colored(at: match.range.location, on: index, of: lines)
        }
    }

    /// A suggestion in prose, which Claude Code draws as inline code: a run of
    /// its own color that opens with the `!` and holds the command. Punctuation
    /// alone can't tell where one starts or ends, or rule out `if ! grep`.
    private static func colored(at start: Int, on index: Int, of lines: [Line]) -> Match? {
        let line = lines[index]
        guard let color = line.colors[start], line.changesColor(at: start) else { return nil }
        let end = line.end(ofRun: color, from: start)
        var text = (line.text as NSString).substring(with: NSRange(location: start, length: end - start))
        // A run reaching the end of its line carries on if the next line opens
        // in the same color.
        var reachesEnd = end == line.colors.count
        for next in lines[(index + 1)...] where reachesEnd {
            let indent = next.text.prefix { $0 == " " }.count
            guard indent < next.colors.count, next.colors[indent] == color else { break }
            let stop = next.end(ofRun: color, from: indent)
            text += " " + (next.text as NSString).substring(with: NSRange(location: indent, length: stop - indent))
            reachesEnd = stop == next.colors.count
        }
        let command = text.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return nil }
        return Match(command: command, range: start..<end)
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    /// Claude Code hard-wraps long lines, so the lines after a suggestion at
    /// its indent are the rest of the command.
    private static func continuation(of index: Int, in lines: [Line]) -> String {
        var rest = ""
        for next in lines[(index + 1)...] {
            guard !next.isBlank, next.indent == lines[index].indent,
                  matches(stopsContinuation, in: next.text).isEmpty else { break }
            rest += " " + next.text.trimmingCharacters(in: .whitespaces)
        }
        return rest
    }

    // MARK: - Typing

    /// Types `!command` into a tmux pane, without submitting it, and makes
    /// that pane the active one so the Enter that follows goes there.
    static func type(_ command: String, intoPane pane: String, run: TmuxPanes.Runner) -> Bool {
        _ = run(["copy-mode", "-q", "-t", pane])  // keys sent in copy mode would drive it
        _ = run(["select-pane", "-t", pane])
        var text = "!" + command
        // tmux reads a trailing `;` as the end of its own command.
        if text.hasSuffix(";") { text = text.dropLast() + "\\;" }
        return run(["send-keys", "-t", pane, "-l", text]) != nil
    }

    /// Types `!command` into the targeted (or focused) kitty window, without submitting it.
    static func type(_ command: String, windowID: Int? = nil, kitty run: KittyRemote.Runner) -> Bool {
        // send-text reads backslash escapes in its argument.
        let text = "!" + command.replacingOccurrences(of: "\\", with: "\\\\")
        let match = windowID.map { "id:\($0)" } ?? "state:focused"
        return run(["send-text", "--match", match, text]) != nil
    }
}

extension TerminalGrid {
    func targets(for suggestions: [BangSuggestion]) -> [HintTarget] {
        suggestions.compactMap { suggestion in
            guard suggestion.span.row < lines else { return nil }
            return HintTarget(frame: rect(for: suggestion.span), role: "AXLink", bang: suggestion.target)
        }
    }
}
