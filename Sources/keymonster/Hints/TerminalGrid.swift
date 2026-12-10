import CoreGraphics

/// How many terminal cells a character covers: 2 for East Asian wide glyphs and
/// emoji, 1 otherwise. Works on grapheme clusters, so a combining sequence
/// counts by its base.
enum CellWidth {
    static func of(_ character: Character) -> Int {
        let scalars = character.unicodeScalars
        // Variation selector 16 asks for the emoji (wide) presentation.
        if scalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
        guard let base = scalars.first?.value else { return 1 }
        return wideRanges.contains { $0.contains(base) } ? 2 : 1
    }

    private static let wideRanges: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
        0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
        0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD
    ]
}

/// The terminal's cell grid placed on screen, to turn spans into rects.
struct TerminalGrid: Equatable {
    /// The text area in AX (global, top-left origin) coordinates.
    let frame: CGRect
    let columns: Int
    let lines: Int

    func rect(for span: CellSpan) -> CGRect {
        let cellWidth = frame.width / CGFloat(max(columns, 1))
        let cellHeight = frame.height / CGFloat(max(lines, 1))
        return CGRect(
            x: frame.minX + CGFloat(span.startColumn) * cellWidth,
            y: frame.minY + CGFloat(span.row) * cellHeight,
            width: CGFloat(span.endColumn - span.startColumn) * cellWidth,
            height: cellHeight
        )
    }

    /// One target per link, labeled on its first row — where it reads naturally.
    /// Committing opens `link.url` itself, so where on the link the badge sits
    /// doesn't matter to the result.
    func targets(for links: [TerminalLink], windowID: Int? = nil) -> [HintTarget] {
        links.compactMap { link in
            guard let span = link.spans.first, span.row < lines else { return nil }
            return HintTarget(frame: rect(for: span), role: "AXLink", linkURL: link.url, kittyWindowID: windowID)
        }
    }

    /// One target per confirmed file, labeled on its first row.
    func targets(for files: [(file: FileTarget, spans: [CellSpan])]) -> [HintTarget] {
        files.compactMap { entry in
            guard let span = entry.spans.first, span.row < lines else { return nil }
            return HintTarget(frame: rect(for: span), role: "AXLink", file: entry.file)
        }
    }

    /// One target per custom Kitty hint provider match, labeled on its first row.
    func targets(for providerMatches: [(provider: ProviderTarget, spans: [CellSpan])]) -> [HintTarget] {
        providerMatches.compactMap { entry in
            guard let span = entry.spans.first, span.row < lines else { return nil }
            return HintTarget(frame: rect(for: span), role: "AXLink", provider: entry.provider)
        }
    }
}
