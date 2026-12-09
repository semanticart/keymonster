import AppKit

/// CoreGraphics drawing for Option 1's anchored intent popover card, kept
/// separate from `HintOverlayView.swift` so both stay focused and compact.
extension HintOverlayView {
    private enum PopoverMetrics {
        static let cardPadding = HintIntentPopoverLayout.cardPadding
        static let headerHeight: CGFloat = 26
        static let rowHeight: CGFloat = 28
        static let footerHeight: CGFloat = 22
        static let dividerGap: CGFloat = 4
        static let caretHeight: CGFloat = 6
        static let rowSubtitleGap: CGFloat = 16
        static let footerGap: CGFloat = 16
    }

    @MainActor
    private enum PopoverFonts {
        static let pill = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
        static let summary = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        static let key = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold)
        static let title = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        static let subtitle = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        static let footer = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    }

    private enum PopoverColors {
        static let cardFill = NSColor(calibratedWhite: 0.11, alpha: 0.96)
        static let cardStroke = NSColor(calibratedWhite: 1.0, alpha: 0.16)
        static let divider = NSColor(calibratedWhite: 1.0, alpha: 0.08)
        static let titleText = NSColor(calibratedWhite: 0.94, alpha: 1.0)
        static let mutedText = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        static let faintText = NSColor(calibratedWhite: 0.46, alpha: 1.0)
        static let spotlightFill = NSColor(calibratedRed: 0.27, green: 0.70, blue: 0.94, alpha: 0.16)
        static let spotlightStroke = NSColor(calibratedRed: 0.27, green: 0.70, blue: 0.94, alpha: 0.90)
        static let filePillFill = NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.34, alpha: 0.20)
        static let filePillText = NSColor(calibratedRed: 1.0, green: 0.75, blue: 0.49, alpha: 1.0)
        static let urlPillFill = NSColor(calibratedRed: 0.27, green: 0.70, blue: 0.94, alpha: 0.20)
        static let urlPillText = NSColor(calibratedRed: 0.50, green: 0.83, blue: 1.0, alpha: 1.0)
        static let providerPillFill = NSColor(calibratedRed: 0.69, green: 0.51, blue: 0.98, alpha: 0.22)
        static let providerPillText = NSColor(calibratedRed: 0.85, green: 0.71, blue: 1.0, alpha: 1.0)
    }

    static func popoverCardWidth(for popover: IntentPopover, in boundsWidth: CGFloat) -> CGFloat {
        let pillWidth = ceil(NSAttributedString(
            string: popover.kindLabel, attributes: [.font: PopoverFonts.pill]
        ).size().width)
        let summaryWidth = ceil(NSAttributedString(
            string: popover.targetSummary, attributes: [.font: PopoverFonts.summary]
        ).size().width)
        let headerWidth = 2 + (pillWidth + 10) + 7 + summaryWidth + 2

        let rowWidths = popover.items.map { item -> CGFloat in
            let titleWidth = ceil(NSAttributedString(
                string: item.title, attributes: [.font: PopoverFonts.title]
            ).size().width)
            if let subtitle = item.subtitle, !subtitle.isEmpty {
                let subWidth = ceil(NSAttributedString(
                    string: subtitle, attributes: [.font: PopoverFonts.subtitle]
                ).size().width)
                return 35 + titleWidth + PopoverMetrics.rowSubtitleGap + subWidth + 4
            }
            return 35 + titleWidth + 8
        }

        let leftFooterWidth = ceil(NSAttributedString(
            string: "⇧\(popover.targetLabel.uppercased())", attributes: [.font: PopoverFonts.footer]
        ).size().width)
        let rightFooterWidth = ceil(NSAttributedString(
            string: "⌫ back · ⎋ cancel", attributes: [.font: PopoverFonts.footer]
        ).size().width)
        let footerWidth = 4 + leftFooterWidth + PopoverMetrics.footerGap + rightFooterWidth + 4

        return HintIntentPopoverLayout.cardWidth(
            headerWidth: headerWidth, rowWidths: rowWidths, footerWidth: footerWidth, boundsWidth: boundsWidth
        )
    }

    func drawIntentPopover(_ popover: IntentPopover) {
        drawSpotlight(around: popover.target)

        let rowCount = CGFloat(popover.items.count)
        let cardHeight = PopoverMetrics.cardPadding * 2
            + PopoverMetrics.headerHeight
            + PopoverMetrics.dividerGap
            + rowCount * PopoverMetrics.rowHeight
            + PopoverMetrics.dividerGap
            + PopoverMetrics.footerHeight

        let region = windowRegion.isEmpty ? bounds : windowRegion
        let cardWidth = Self.popoverCardWidth(for: popover, in: region.width)
        let cardSize = CGSize(width: cardWidth, height: cardHeight)
        let layout = HintIntentPopoverLayout.layout(
            target: popover.target, cardSize: cardSize, bounds: region
        )

        drawPopoverCardShell(layout)
        drawPopoverHeader(popover, in: layout.card)
        drawPopoverRows(popover.items, in: layout.card)
        drawPopoverFooter(popover.targetLabel, in: layout.card)
    }

    private func drawSpotlight(around target: CGRect) {
        let spotlight = target.insetBy(dx: -3, dy: -2)
        let path = NSBezierPath(roundedRect: spotlight, xRadius: 4, yRadius: 4)
        PopoverColors.spotlightFill.setFill()
        path.fill()
        PopoverColors.spotlightStroke.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func drawPopoverCardShell(_ layout: HintIntentPopoverLayout.Layout) {
        let card = layout.card
        let path = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10)

        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.shadowBlurRadius = 18
        shadow.set()
        PopoverColors.cardFill.setFill()
        path.fill()
        NSGraphicsContext.current?.restoreGraphicsState()

        PopoverColors.cardStroke.setStroke()
        path.lineWidth = 1
        path.stroke()

        drawPopoverCaret(layout)
    }

    private func drawPopoverCaret(_ layout: HintIntentPopoverLayout.Layout) {
        guard layout.caretDirection != .hidden else { return }
        let card = layout.card
        let halfBase = HintIntentPopoverLayout.caretHalfBase
        let isUpward = layout.caretDirection == .upward
        let baseY = isUpward ? card.minY : card.maxY
        let tipY = isUpward ? baseY - PopoverMetrics.caretHeight : baseY + PopoverMetrics.caretHeight
        let tuckY: CGFloat = isUpward ? 1 : -1

        let body = NSBezierPath()
        body.move(to: CGPoint(x: layout.caretX - halfBase, y: baseY + tuckY))
        body.line(to: CGPoint(x: layout.caretX, y: tipY))
        body.line(to: CGPoint(x: layout.caretX + halfBase, y: baseY + tuckY))
        body.close()
        PopoverColors.cardFill.setFill()
        body.fill()

        let edges = NSBezierPath()
        edges.move(to: CGPoint(x: layout.caretX - halfBase, y: baseY))
        edges.line(to: CGPoint(x: layout.caretX, y: tipY))
        edges.line(to: CGPoint(x: layout.caretX + halfBase, y: baseY))
        PopoverColors.cardStroke.setStroke()
        edges.lineWidth = 1
        edges.stroke()
    }

    private func drawPopoverHeader(_ popover: IntentPopover, in card: CGRect) {
        let pad = PopoverMetrics.cardPadding
        let headerRect = CGRect(
            x: card.minX + pad,
            y: card.minY + pad,
            width: card.width - pad * 2,
            height: PopoverMetrics.headerHeight
        )

        let pillFont = PopoverFonts.pill
        let (pillFill, pillTextColor): (NSColor, NSColor) = switch popover.kindLabel {
        case "FILE": (PopoverColors.filePillFill, PopoverColors.filePillText)
        case "URL": (PopoverColors.urlPillFill, PopoverColors.urlPillText)
        default: (PopoverColors.providerPillFill, PopoverColors.providerPillText)
        }
        let pillAttr = NSAttributedString(
            string: popover.kindLabel,
            attributes: [.font: pillFont, .foregroundColor: pillTextColor]
        )
        let pillTextSize = pillAttr.size()
        let pillRect = CGRect(
            x: headerRect.minX + 2,
            y: headerRect.midY - (pillTextSize.height + 4) / 2 - 2,
            width: pillTextSize.width + 10,
            height: pillTextSize.height + 4
        )
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4)
        pillFill.setFill()
        pillPath.fill()
        pillAttr.draw(at: CGPoint(x: pillRect.minX + 5, y: pillRect.minY + 2))

        let summaryParagraph = NSMutableParagraphStyle()
        summaryParagraph.lineBreakMode = .byTruncatingMiddle
        let summaryAttr = NSAttributedString(
            string: popover.targetSummary,
            attributes: [
                .font: PopoverFonts.summary,
                .foregroundColor: PopoverColors.mutedText,
                .paragraphStyle: summaryParagraph
            ]
        )
        let summaryX = pillRect.maxX + 7
        let summaryRect = CGRect(
            x: summaryX,
            y: headerRect.midY - summaryAttr.size().height / 2 - 2,
            width: max(0, headerRect.maxX - summaryX - 2),
            height: summaryAttr.size().height
        )
        summaryAttr.draw(with: summaryRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        let dividerY = headerRect.maxY - 1
        PopoverColors.divider.setFill()
        CGRect(x: headerRect.minX, y: dividerY, width: headerRect.width, height: 1).fill()
    }

    private func drawPopoverRows(_ items: [HintIntent], in card: CGRect) {
        let pad = PopoverMetrics.cardPadding
        let startY = card.minY + pad + PopoverMetrics.headerHeight + PopoverMetrics.dividerGap
        let rowWidth = card.width - pad * 2

        for (index, item) in items.enumerated() {
            let rowRect = CGRect(
                x: card.minX + pad,
                y: startY + CGFloat(index) * PopoverMetrics.rowHeight,
                width: rowWidth,
                height: PopoverMetrics.rowHeight
            )
            drawIntentRow(item, in: rowRect)
        }
    }

    private func drawIntentRow(_ item: HintIntent, in rowRect: CGRect) {
        let keycapRect = CGRect(x: rowRect.minX + 4, y: rowRect.midY - 10, width: 22, height: 20)
        let keycapPath = NSBezierPath(roundedRect: keycapRect, xRadius: 4, yRadius: 4)
        Self.fill.setFill()
        keycapPath.fill()
        Self.stroke.setStroke()
        keycapPath.lineWidth = 1
        keycapPath.stroke()

        let keyFont = PopoverFonts.key
        let keyAttr = NSAttributedString(
            string: String(item.key).uppercased(),
            attributes: [.font: keyFont, .foregroundColor: Self.ink]
        )
        let keySize = keyAttr.size()
        keyAttr.draw(at: CGPoint(
            x: keycapRect.midX - keySize.width / 2,
            y: keycapRect.midY - keyFont.ascender + keyFont.capHeight / 2
        ))

        var titleRightLimit = rowRect.maxX - 4
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            let subAttr = NSAttributedString(
                string: subtitle,
                attributes: [.font: PopoverFonts.subtitle, .foregroundColor: PopoverColors.faintText]
            )
            let subSize = subAttr.size()
            let subX = rowRect.maxX - subSize.width - 4
            subAttr.draw(at: CGPoint(x: subX, y: rowRect.midY - subSize.height / 2))
            titleRightLimit = subX - 12
        }

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingTail
        let titleAttr = NSAttributedString(
            string: item.title,
            attributes: [
                .font: PopoverFonts.title,
                .foregroundColor: PopoverColors.titleText,
                .paragraphStyle: titleParagraph
            ]
        )
        let titleSize = titleAttr.size()
        let titleX = keycapRect.maxX + 9
        let titleRect = CGRect(
            x: titleX,
            y: rowRect.midY - titleSize.height / 2,
            width: max(0, titleRightLimit - titleX),
            height: titleSize.height
        )
        titleAttr.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawPopoverFooter(_ targetLabel: String, in card: CGRect) {
        let pad = PopoverMetrics.cardPadding
        let footerRect = CGRect(
            x: card.minX + pad,
            y: card.maxY - pad - PopoverMetrics.footerHeight,
            width: card.width - pad * 2,
            height: PopoverMetrics.footerHeight
        )
        PopoverColors.divider.setFill()
        CGRect(x: footerRect.minX, y: footerRect.minY, width: footerRect.width, height: 1).fill()

        let footFont = PopoverFonts.footer
        let leftAttr = NSAttributedString(
            string: "⇧\(targetLabel.uppercased())",
            attributes: [.font: footFont, .foregroundColor: PopoverColors.faintText]
        )
        let rightAttr = NSAttributedString(
            string: "⌫ back · ⎋ cancel",
            attributes: [.font: footFont, .foregroundColor: PopoverColors.faintText]
        )
        let textY = footerRect.midY - leftAttr.size().height / 2 + 1
        leftAttr.draw(at: CGPoint(x: footerRect.minX + 4, y: textY))
        rightAttr.draw(at: CGPoint(x: footerRect.maxX - rightAttr.size().width - 4, y: textY))
    }

    /// A centered pill message hugging `bannerEdge`. Wraps to multiple lines,
    /// capping its width so a long prompt never runs past a narrow window.
    func drawBanner(_ text: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 2
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: Self.ink,
            .paragraphStyle: paragraph
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let padding = CGSize(width: 14, height: 8)
        let region = windowRegion.isEmpty ? bounds : windowRegion
        let maxTextWidth = min(max(region.width * 0.8, 240), 560)
        let measured = string.boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textSize = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        let height = textSize.height + padding.height * 2
        // Flipped view: minY is the window's top edge.
        let inset = region.height * 0.12
        let pill = CGRect(
            x: region.midX - textSize.width / 2 - padding.width,
            y: bannerEdge == .top ? region.minY + inset : region.maxY - inset - height,
            width: textSize.width + padding.width * 2,
            height: height
        )
        let path = NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8)
        Self.fill.setFill()
        path.fill()
        Self.stroke.setStroke()
        path.lineWidth = 1
        path.stroke()
        string.draw(
            with: CGRect(
                x: pill.minX + padding.width, y: pill.minY + padding.height,
                width: textSize.width, height: textSize.height
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
    }
}
