import CoreGraphics
import Foundation

/// An alternate action available for a hint target when Shift is held while
/// typing its label.
struct HintIntent: Equatable {
    enum Action: Equatable {
        case copyText(String)
        case openFile(FileTarget, intent: String)
        case runProviderAction(ProviderAction.Target, match: ProviderTarget)
    }

    let key: Character
    let title: String
    let subtitle: String?
    let action: Action
}

/// Maps hint targets to their Shift-held intents and popover header metadata.
enum HintIntents {
    struct Header: Equatable {
        let kindLabel: String
        let summary: String
    }

    static func forTarget(_ target: HintTarget) -> [HintIntent] {
        if let provider = target.provider {
            return provider.actions.map { action in
                HintIntent(
                    key: action.actionKey,
                    title: action.actionLabel,
                    subtitle: action.subtitle,
                    action: .runProviderAction(action.target, match: provider)
                )
            }
        }
        if let url = target.linkURL {
            return [
                HintIntent(key: "y", title: "Copy URL", subtitle: "clipboard", action: .copyText(url))
            ]
        }
        if let file = target.file {
            return fileIntents(for: file)
        }
        return []
    }

    private static func fileIntents(for file: FileTarget) -> [HintIntent] {
        var seen: Set<String> = [file.path]
        var result: [HintIntent] = [
            HintIntent(
                key: "y",
                title: "Copy path",
                subtitle: "clipboard",
                action: .copyText(file.path)
            )
        ]
        if let line = file.line, seen.insert(file.pathWithLocation).inserted {
            let suffix = file.column.map { ":\(line):\($0)" } ?? ":\(line)"
            result.append(HintIntent(
                key: "l",
                title: "Copy path with line",
                subtitle: suffix,
                action: .copyText(file.pathWithLocation)
            ))
        }
        if let printed = file.printed, !printed.isEmpty, seen.insert(printed).inserted {
            result.append(HintIntent(
                key: "p",
                title: "Copy as printed",
                subtitle: abbreviatedSubtitle(printed),
                action: .copyText(printed)
            ))
        }
        result.append(HintIntent(
            key: "w",
            title: "New kitty window",
            subtitle: "same tmux",
            action: .openFile(file, intent: "kitty-window")
        ))
        result.append(HintIntent(
            key: "s",
            title: "New tmux session",
            subtitle: nil,
            action: .openFile(file, intent: "tmux-session")
        ))
        return result
    }

    private static func abbreviatedSubtitle(_ text: String, maxLength: Int = 28) -> String {
        guard text.count > maxLength else { return text }
        let suffixCount = max(1, maxLength - 9)
        return "\(text.prefix(8))…\(text.suffix(suffixCount))"
    }

    static func header(for target: HintTarget) -> Header {
        if let provider = target.provider {
            return Header(kindLabel: provider.kind, summary: provider.summary)
        }
        if let file = target.file {
            let name = (file.path as NSString).lastPathComponent
            let summary = file.line.map { "\(name):\($0)" } ?? name
            return Header(kindLabel: "FILE", summary: summary)
        }
        if let url = target.linkURL {
            let summary: String
            if url.hasPrefix("https://") {
                summary = String(url.dropFirst("https://".count))
            } else if url.hasPrefix("http://") {
                summary = String(url.dropFirst("http://".count))
            } else {
                summary = url
            }
            return Header(kindLabel: "URL", summary: summary)
        }
        return Header(kindLabel: "ACTION", summary: "")
    }
}

/// Pure positioning for Option 1's anchored intent popover card, in view
/// coordinates (top-left origin).
enum HintIntentPopoverLayout {
    enum CaretDirection: Equatable {
        case upward, downward, hidden
    }

    struct Layout: Equatable {
        let card: CGRect
        let caretDirection: CaretDirection
        let caretX: CGFloat
    }

    static let gap: CGFloat = 8
    static let caretHalfBase: CGFloat = 5
    static let minCardWidth: CGFloat = 276
    static let maxCardWidth: CGFloat = 640
    static let horizontalMargin: CGFloat = 16
    static let cardPadding: CGFloat = 8

    static func cardWidth(
        headerWidth: CGFloat,
        rowWidths: [CGFloat],
        footerWidth: CGFloat,
        boundsWidth: CGFloat
    ) -> CGFloat {
        let widestInner = max(headerWidth, footerWidth, rowWidths.max() ?? 0)
        let desired = ceil(widestInner) + cardPadding * 2
        let upperBound: CGFloat
        if boundsWidth > 0 {
            let fitted = max(boundsWidth - horizontalMargin, min(boundsWidth, minCardWidth))
            upperBound = min(maxCardWidth, fitted)
        } else {
            upperBound = maxCardWidth
        }
        let lowerBound = min(minCardWidth, upperBound)
        return min(max(desired, lowerBound), upperBound)
    }

    static func layout(target: CGRect, cardSize: CGSize, bounds: CGRect) -> Layout {
        let maxX = max(bounds.minX, bounds.maxX - cardSize.width)
        let originX = min(max(target.minX, bounds.minX), maxX)

        let belowY = target.maxY + gap
        let aboveY = target.minY - gap - cardSize.height
        let originY: CGFloat
        if belowY + cardSize.height <= bounds.maxY {
            originY = belowY
        } else if aboveY >= bounds.minY {
            originY = aboveY
        } else {
            let maxY = max(bounds.minY, bounds.maxY - cardSize.height)
            originY = min(max(belowY, bounds.minY), maxY)
        }

        let card = CGRect(x: originX, y: originY, width: cardSize.width, height: cardSize.height)
        let caretDirection: CaretDirection
        if card.minY >= target.maxY {
            caretDirection = .upward
        } else if card.maxY <= target.minY {
            caretDirection = .downward
        } else {
            caretDirection = .hidden
        }

        let idealCaretX = target.minX + min(20, target.width / 2)
        let caretX: CGFloat
        if card.width < 24 {
            caretX = card.midX
        } else {
            caretX = min(max(idealCaretX, card.minX + 12), card.maxX - 12)
        }

        return Layout(card: card, caretDirection: caretDirection, caretX: caretX)
    }
}
