import CryptoKit
import Darwin
import Foundation

enum FaviconURLPolicy: Sendable {
    private static let allowedSchemes: Set<String> = ["http", "https"]
    private static let maxSafeHostLength = 100

    static func isAllowedScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme)
    }

    static func isPublicHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        if host.hasSuffix(".") {
            host = String(host.dropLast())
        }
        guard !host.isEmpty else { return false }
        if isReservedHostname(host) { return false }
        if let ipv4 = parseIPv4(host) { return !isPrivateIPv4(ipv4) }
        if let ipv6 = parseIPv6(host) { return !isPrivateIPv6(ipv6) }
        return true
    }

    static func isPublicFetchableURL(_ url: URL) -> Bool {
        guard isAllowedScheme(url), let host = url.host else { return false }
        return isPublicHost(host)
    }

    static func cacheFilename(for host: String) -> String {
        let lower = host.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        var cleaned = String(lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: "_")
        }
        if cleaned.isEmpty || cleaned.hasPrefix(".") {
            cleaned = "_" + cleaned
        }
        let needsHash = cleaned != lower || cleaned.count > maxSafeHostLength
        guard needsHash else { return cleaned }
        let digest = SHA256.hash(data: Data(host.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let stem = String(cleaned.prefix(maxSafeHostLength))
        return "\(stem)-\(hex)"
    }

    private static func isReservedHostname(_ host: String) -> Bool {
        if host == "localhost" { return true }
        let blockedSuffixes = [".localhost", ".local", ".internal", ".arpa"]
        return blockedSuffixes.contains { host.hasSuffix($0) }
    }

    private static func parseIPv4(_ host: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    private static func isPrivateIPv4(_ ipValue: UInt32) -> Bool {
        let first = (ipValue >> 24) & 0xFF
        let second = (ipValue >> 16) & 0xFF
        if first == 0 || first == 10 || first == 127 || first >= 224 { return true }
        if first == 100 && (64...127).contains(second) { return true }
        if first == 169 && second == 254 { return true }
        if first == 172 && (16...31).contains(second) { return true }
        if first == 192 && second == 168 { return true }
        return false
    }

    private static func parseIPv6(_ host: String) -> in6_addr? {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, host, &addr) == 1 else { return nil }
        return addr
    }

    private static func isPrivateIPv6(_ addr: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return true }
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        if bytes[0] == 0xFF { return true }
        if (bytes[0] & 0xFE) == 0xFC { return true }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        let isMapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
        if isMapped {
            let ipv4Value = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPrivateIPv4(ipv4Value)
        }
        return false
    }
}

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
                      let url = URL(string: href, relativeTo: pageURL)?.absoluteURL,
                      FaviconURLPolicy.isPublicFetchableURL(url) else { continue }
                return url
            }
        }
        return nil
    }

    /// Caps HTML at 64 KB first, then slices up to `</head>` so multi-megabyte bodies aren't scanned.
    private static func headSlice(of html: String) -> String {
        let bounded = html.prefix(headScanLimit)
        if let endHead = bounded.range(of: "</head>", options: [.caseInsensitive]) {
            return String(bounded[..<endHead.upperBound])
        }
        return String(bounded)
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
