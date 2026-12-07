import Foundation

/// Extracts the icon url a page's `<head>` declares via a `<link>` tag —
/// `FaviconStore`'s fallback for sites that don't serve a conventional
/// `/favicon.ico` (site builders like Webflow and Squarespace only declare
/// an icon this way, often on a different host/CDN entirely). Regex-based
/// rather than a real HTML parser: this one tag shape is all that's ever
/// needed, and pulling in an HTML parsing dependency for it isn't worth it.
/// Pure and Foundation-only so it's unit-tested against literal HTML strings.
enum FaviconLinkParser {
    /// `rel` values, in priority order: a plain icon wins over an Apple
    /// touch icon (usually a large iOS-home-screen image) regardless of
    /// which `<link>` appears first in the document.
    private static let relTiers: [[String]] = [
        ["icon", "shortcut icon"],
        ["apple-touch-icon", "apple-touch-icon-precomposed"]
    ]

    private static let headScanLimit = 65_536

    private static let linkTagRegex = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: "<link\\b[^>]*>", options: [.caseInsensitive]
    )
    private static let relDoubleRegex = attributeRegex("rel", quote: "\"", negated: "\"")
    private static let relSingleRegex = attributeRegex("rel", quote: "'", negated: "'")
    private static let hrefDoubleRegex = attributeRegex("href", quote: "\"", negated: "\"")
    private static let hrefSingleRegex = attributeRegex("href", quote: "'", negated: "'")

    private static func attributeRegex(_ name: String, quote: String, negated: String) -> NSRegularExpression {
        try! NSRegularExpression( // swiftlint:disable:this force_try
            pattern: "\\b\(name)\\s*=\\s*\(quote)([^\(negated)]*)\(quote)",
            options: [.caseInsensitive]
        )
    }

    /// The best icon url declared in `html`'s `<link>` tags, resolved against
    /// `pageURL` (so a relative or protocol-relative href still works), or
    /// nil if none of the recognized rel values are present.
    static func iconURL(in html: String, pageURL: URL) -> URL? {
        let head = headSlice(of: html)
        let tags = linkTags(in: head)
        for tier in relTiers {
            for tag in tags {
                guard let rel = attribute(double: relDoubleRegex, single: relSingleRegex, in: tag)?.lowercased(),
                      tier.contains(rel),
                      let href = attribute(double: hrefDoubleRegex, single: hrefSingleRegex, in: tag),
                      let url = URL(string: href, relativeTo: pageURL) else { continue }
                return url.absoluteURL
            }
        }
        return nil
    }

    /// Slices HTML up to `</head>` (or caps at 64 KB) so multi-megabyte bodies aren't regex-scanned.
    private static func headSlice(of html: String) -> String {
        if let endHead = html.range(of: "</head>", options: [.caseInsensitive]) {
            return String(html[..<endHead.upperBound])
        }
        if html.count > headScanLimit {
            return String(html.prefix(headScanLimit))
        }
        return html
    }

    private static func linkTags(in html: String) -> [String] {
        let range = NSRange(html.startIndex..., in: html)
        return linkTagRegex.matches(in: html, range: range).compactMap {
            Range($0.range, in: html).map { String(html[$0]) }
        }
    }

    private static func attribute(
        double: NSRegularExpression, single: NSRegularExpression, in tag: String
    ) -> String? {
        firstGroup(using: double, in: tag) ?? firstGroup(using: single, in: tag)
    }

    private static func firstGroup(using regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let group = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[group])
    }
}
