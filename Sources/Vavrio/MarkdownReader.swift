import AppKit

/// A native reading view for common Markdown; never executes HTML or loads remote media.
@MainActor
final class MarkdownReader {
    struct BlockAnchor {
        let sourceLine: Int
        let characterOffset: Int
    }

    let view = NSScrollView()
    let textView = WritingTextView(frame: .zero)
    private var work: Task<Void, Never>?
    private var lastText: String?
    private var anchors: [BlockAnchor] = []
    private var totalSourceLines = 1
    private var isSyncingScroll = false
    private nonisolated(unsafe) var scrollObserver: NSObjectProtocol?
    var onScrollFractionChanged: ((Double) -> Void)?
    var onTopSourceLineChanged: ((Double) -> Void)?

    init() {
        view.hasVerticalScroller = true
        view.autohidesScrollers = true
        view.borderType = .noBorder
        view.contentView.postsBoundsChangedNotifications = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.updateMargins()
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        view.documentView = textView

        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: view.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleBoundsDidChange()
            }
        }
    }

    deinit {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
    }

    private var pendingLine: Int?
    private var rendering = false
    func navigate(to line: Int) {
        if rendering { pendingLine = line }
        else { syncScroll(toSourceLine: Double(line)) }
    }

    func update(_ source: String) {
        guard source != lastText else { return }
        lastText = source
        rendering = true
        pendingLine = nil
        work?.cancel()
        work = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled else { return }
            let truncated = source.count > MarkdownParser.characterLimit
            let limited = truncated ? String(source.prefix(MarkdownParser.characterLimit)) : source

            // Parse blocks, inline runs, and syntax-tokenize code off the main actor.
            let parsed = await Task.detached(priority: .userInitiated) {
                MarkdownParser.parseDocument(limited)
            }.value
            guard !Task.isCancelled, let self else { return }

            let origin = view.contentView.bounds.origin
            let (rendered, blockAnchors) = Self.renderDocument(parsed, truncated: truncated, preferences: textView.preferences)
            anchors = blockAnchors
            totalSourceLines = max(1, parsed.totalLines)
            isSyncingScroll = true
            textView.textStorage?.setAttributedString(rendered)
            if let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            let maxY = max(0, textView.bounds.height - view.contentView.bounds.height)
            let clamped = NSPoint(x: origin.x, y: min(max(0, origin.y), maxY))
            view.contentView.scroll(to: clamped)
            view.reflectScrolledClipView(view.contentView)
            isSyncingScroll = false
            rendering = false
            if let pendingLine { navigate(to: pendingLine); self.pendingLine = nil }
        }
    }

    func suspend() { work?.cancel(); lastText = nil }

    func clear() {
        work?.cancel(); lastText = nil
        anchors = []
        totalSourceLines = 1
        textView.string = "Open a Markdown file to read it here."
    }

    func scrollFraction() -> Double {
        let maxY = textView.bounds.height - view.contentView.bounds.height
        guard maxY > 1 else { return 0 }
        return min(1, max(0, Double(view.contentView.bounds.origin.y / maxY)))
    }

    func syncScroll(fraction: Double) {
        guard !isSyncingScroll else { return }
        let clampedFraction = min(1, max(0, fraction))
        if let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: container)
        }
        let maxY = textView.bounds.height - view.contentView.bounds.height
        guard maxY > 1 else { return }
        let targetY = CGFloat(clampedFraction) * maxY
        scrollToY(targetY)
    }

    func syncScroll(toSourceLine line: Double) {
        guard !isSyncingScroll else { return }
        guard !anchors.isEmpty,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else {
            let fallback = totalSourceLines > 1 ? line / Double(totalSourceLines - 1) : 0
            syncScroll(fraction: fallback)
            return
        }
        layoutManager.ensureLayout(for: container)
        let maxY = textView.bounds.height - view.contentView.bounds.height
        guard maxY > 1 else { return }

        let targetY: CGFloat
        if line <= Double(anchors[0].sourceLine) {
            targetY = 0
        } else if let last = anchors.last, line >= Double(last.sourceLine) {
            let lastY = yPosition(forCharacterOffset: last.characterOffset, layoutManager: layoutManager)
            let remaining = Double(max(1, totalSourceLines - last.sourceLine))
            let ratio = min(1, max(0, (line - Double(last.sourceLine)) / remaining))
            targetY = lastY + CGFloat(ratio) * max(0, maxY - lastY)
        } else {
            var low = 0
            var high = anchors.count - 1
            while low + 1 < high {
                let mid = (low + high) / 2
                if Double(anchors[mid].sourceLine) <= line { low = mid } else { high = mid }
            }
            let lower = anchors[low]
            let upper = anchors[high]
            let lowerY = yPosition(forCharacterOffset: lower.characterOffset, layoutManager: layoutManager)
            let upperY = yPosition(forCharacterOffset: upper.characterOffset, layoutManager: layoutManager)
            let span = max(1, Double(upper.sourceLine - lower.sourceLine))
            let t = min(1, max(0, (line - Double(lower.sourceLine)) / span))
            targetY = lowerY + CGFloat(t) * (upperY - lowerY)
        }
        scrollToY(min(max(0, targetY), maxY))
    }

    func topSourceLine() -> Double? {
        guard !anchors.isEmpty,
              let layoutManager = textView.layoutManager else { return nil }
        let visibleY = view.contentView.bounds.origin.y
        if visibleY <= 1 { return 0 }
        let maxY = textView.bounds.height - view.contentView.bounds.height
        if maxY > 1 && visibleY >= maxY - 1 { return Double(max(0, totalSourceLines - 1)) }

        let charIndex = textView.topVisibleCharacter()

        if charIndex <= anchors[0].characterOffset { return Double(anchors[0].sourceLine) }
        if let last = anchors.last, charIndex >= last.characterOffset {
            let lastY = yPosition(forCharacterOffset: last.characterOffset, layoutManager: layoutManager)
            let spanY = max(1, maxY - lastY)
            let t = min(1, max(0, Double((visibleY - lastY) / spanY)))
            return Double(last.sourceLine) + t * Double(max(0, totalSourceLines - 1 - last.sourceLine))
        }

        var low = 0
        var high = anchors.count - 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if anchors[mid].characterOffset <= charIndex { low = mid } else { high = mid }
        }
        let lower = anchors[low]
        let upper = anchors[high]
        let lowerY = yPosition(forCharacterOffset: lower.characterOffset, layoutManager: layoutManager)
        let upperY = yPosition(forCharacterOffset: upper.characterOffset, layoutManager: layoutManager)
        let spanY = max(1, upperY - lowerY)
        let t = min(1, max(0, Double((visibleY - lowerY) / spanY)))
        return Double(lower.sourceLine) + t * Double(upper.sourceLine - lower.sourceLine)
    }

    private func yPosition(forCharacterOffset offset: Int, layoutManager: NSLayoutManager) -> CGFloat {
        let length = textView.textStorage?.length ?? 0
        guard length > 0 else { return 0 }
        let clamped = min(max(0, offset), length - 1)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: clamped)
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        return rect.origin.y + textView.textContainerInset.height
    }

    private func scrollToY(_ targetY: CGFloat) {
        if abs(view.contentView.bounds.origin.y - targetY) < 1 { return }
        isSyncingScroll = true
        view.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        view.reflectScrolledClipView(view.contentView)
        isSyncingScroll = false
    }

    private func handleBoundsDidChange() {
        guard !isSyncingScroll else { return }
        if let onTopSourceLineChanged, let line = topSourceLine() {
            onTopSourceLineChanged(line)
        } else {
            onScrollFractionChanged?(scrollFraction())
        }
    }

    static func render(_ source: String) -> NSAttributedString {
        let truncated = source.count > MarkdownParser.characterLimit
        let limited = truncated ? String(source.prefix(MarkdownParser.characterLimit)) : source
        return renderDocument(MarkdownParser.parseDocument(limited), truncated: truncated).attributed
    }

    static func renderBlocks(_ blocks: [MarkdownBlock], truncated: Bool = false) -> NSAttributedString {
        let parsed = ParsedMarkdownDocument(blocks: blocks, totalLines: max(1, blocks.count), inlineCache: [:])
        return renderDocument(parsed, truncated: truncated).attributed
    }

    static func renderDocument(_ document: ParsedMarkdownDocument, truncated: Bool = false,
                               preferences: WritingPreferences = WritingPreferences()) -> (attributed: NSAttributedString, anchors: [BlockAnchor]) {
        let output = NSMutableAttributedString(string: "")
        var anchors: [BlockAnchor] = []
        anchors.reserveCapacity(document.blocks.count)
        let inlineCache = document.inlineCache
        let prose = preferences.font(offset: -1)
        let lineSpacing = max(0, CGFloat(preferences.spacing) - 1.5)

        var previousWasEmpty = false
        for block in document.blocks {
            if case .emptyLine = block {
                // Structural blocks already carry paragraph spacing; only emit an extra
                // spacer for consecutive intentional blank lines.
                if previousWasEmpty {
                    let spacer = NSMutableParagraphStyle()
                    spacer.paragraphSpacing = 4
                    output.append(NSAttributedString(string: "\n", attributes: [
                        .font: NSFont.systemFont(ofSize: 8),
                        .paragraphStyle: spacer
                    ]))
                }
                previousWasEmpty = true
                continue
            }
            previousWasEmpty = false
            anchors.append(BlockAnchor(sourceLine: block.sourceLine, characterOffset: output.length))

            switch block {
            case .emptyLine:
                break

            case .heading(let level, let text, _):
                let sizes: [CGFloat] = [28, 23, 19, 17, 15.5, 14.5]
                let clamped = min(max(level, 1), 6)
                let size = sizes[clamped - 1]
                let weight: NSFont.Weight = clamped <= 2 ? .bold : .semibold
                let font = preferences.font(offset: size - 16, weight: weight)
                let color: NSColor = clamped == 6 ? .secondaryLabelColor : .labelColor
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = clamped <= 2 ? 16 : 12
                paragraph.paragraphSpacing = clamped <= 2 ? 10 : 7
                paragraph.lineSpacing = 2
                appendInline(text, cache: inlineCache, to: output, font: font, color: color, paragraph: paragraph)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font, .foregroundColor: color, .paragraphStyle: paragraph
                ]))

            case .paragraph(let text, _):
                let font = prose
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacing = 8
                paragraph.lineSpacing = lineSpacing
                appendInline(text, cache: inlineCache, to: output, font: font, color: .labelColor, paragraph: paragraph)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
                ]))

            case .blockquote(let depth, let text, _):
                let font = prose
                let indent = CGFloat(depth) * 16
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacing = 6
                paragraph.lineSpacing = lineSpacing
                paragraph.firstLineHeadIndent = indent
                paragraph.headIndent = indent + 14
                let bars = String(repeating: "▎ ", count: depth)
                output.append(NSAttributedString(string: bars, attributes: [
                    .font: preferences.font(offset: -1, weight: .semibold),
                    .foregroundColor: NSColor.controlAccentColor.withAlphaComponent(0.65),
                    .paragraphStyle: paragraph
                ]))
                appendInline(text, cache: inlineCache, to: output, font: font, color: .secondaryLabelColor, paragraph: paragraph)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph
                ]))

            case .listItem(let kind, let indentLevel, let text, _):
                let font = prose
                let baseIndent = CGFloat(indentLevel) * 20
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacing = 5
                paragraph.lineSpacing = lineSpacing
                paragraph.firstLineHeadIndent = baseIndent
                paragraph.headIndent = baseIndent + 20

                let marker: String
                var markerColor: NSColor = .secondaryLabelColor
                var textColor: NSColor = .labelColor
                var strike = false
                switch kind {
                case .bullet:
                    marker = indentLevel == 0 ? "• " : indentLevel == 1 ? "◦ " : "▪ "
                case .ordered(let number):
                    marker = number + " "
                case .task(let checked):
                    marker = checked ? "☑ " : "☐ "
                    markerColor = checked ? .systemGreen : .secondaryLabelColor
                    if checked {
                        textColor = .secondaryLabelColor
                        strike = true
                    }
                }
                output.append(NSAttributedString(string: marker, attributes: [
                    .font: font, .foregroundColor: markerColor, .paragraphStyle: paragraph
                ]))
                appendInline(text, cache: inlineCache, to: output, font: font, color: textColor, paragraph: paragraph, strikethrough: strike)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font, .foregroundColor: textColor, .paragraphStyle: paragraph
                ]))

            case .thematicBreak:
                let ruleBlock = NSTextBlock()
                ruleBlock.setContentWidth(100, type: .percentageValueType)
                ruleBlock.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                ruleBlock.setBorderColor(.separatorColor, for: .maxY)
                ruleBlock.setWidth(6, type: .absoluteValueType, for: .margin, edge: .minY)
                ruleBlock.setWidth(10, type: .absoluteValueType, for: .margin, edge: .maxY)
                let paragraph = NSMutableParagraphStyle()
                paragraph.textBlocks = [ruleBlock]
                paragraph.maximumLineHeight = 2
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 1),
                    .paragraphStyle: paragraph
                ]))

            case .codeBlock(let language, let lines, _):
                let codeFont = preferences.codeFont
                let bg = NSColor.quaternaryLabelColor.withAlphaComponent(0.18)
                if let language, !language.isEmpty {
                    let headerStyle = NSMutableParagraphStyle()
                    headerStyle.paragraphSpacingBefore = 8
                    headerStyle.paragraphSpacing = 2
                    headerStyle.firstLineHeadIndent = 12
                    headerStyle.headIndent = 12
                    output.append(NSAttributedString(string: language.uppercased() + "\n", attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .backgroundColor: bg,
                        .paragraphStyle: headerStyle
                    ]))
                }
                for (index, tokens) in lines.enumerated() {
                    let lineStyle = NSMutableParagraphStyle()
                    lineStyle.paragraphSpacingBefore = (language == nil && index == 0) ? 8 : 0
                    lineStyle.paragraphSpacing = index == lines.count - 1 ? 10 : 1.5
                    lineStyle.lineSpacing = 2
                    lineStyle.firstLineHeadIndent = 12
                    lineStyle.headIndent = 12
                    if tokens.isEmpty {
                        output.append(NSAttributedString(string: " \n", attributes: [
                            .font: codeFont, .foregroundColor: NSColor.labelColor,
                            .backgroundColor: bg, .paragraphStyle: lineStyle
                        ]))
                    } else {
                        for token in tokens {
                            output.append(NSAttributedString(string: token.text, attributes: [
                                .font: tokenFont(for: token.kind, base: codeFont),
                                .foregroundColor: tokenColor(for: token.kind),
                                .backgroundColor: bg,
                                .paragraphStyle: lineStyle
                            ]))
                        }
                        output.append(NSAttributedString(string: "\n", attributes: [
                            .font: codeFont, .foregroundColor: NSColor.labelColor,
                            .backgroundColor: bg, .paragraphStyle: lineStyle
                        ]))
                    }
                }

            case .table(let headers, let alignments, let rows, _):
                appendTable(headers: headers, alignments: alignments, rows: rows, cache: inlineCache, to: output)
            }
        }

        if truncated {
            let noticeStyle = NSMutableParagraphStyle()
            noticeStyle.paragraphSpacingBefore = 12
            output.append(NSAttributedString(
                string: "\nReader limited to the first 200,000 characters. The source editor contains the complete file.\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: noticeStyle
                ]
            ))
        }
        return (output, anchors)
    }

    private static func appendTable(headers: [String], alignments: [TableAlignment], rows: [[String]],
                                    cache: [String: [InlineRun]], to output: NSMutableAttributedString) {
        let table = NSTextTable()
        table.numberOfColumns = headers.count
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        table.setContentWidth(100, type: .percentageValueType)

        let allRows = [headers] + rows
        for (rowIndex, cells) in allRows.enumerated() {
            let isHeader = rowIndex == 0
            let font = NSFont.systemFont(ofSize: 13.5, weight: isHeader ? .semibold : .regular)
            for (colIndex, cellText) in cells.enumerated() {
                let block = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1,
                                             startingColumn: colIndex, columnSpan: 1)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(.separatorColor)
                block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)
                if isHeader {
                    block.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.25)
                } else if rowIndex % 2 == 0 {
                    block.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.08)
                }

                let paragraph = NSMutableParagraphStyle()
                paragraph.textBlocks = [block]
                paragraph.lineSpacing = 2
                let align = colIndex < alignments.count ? alignments[colIndex] : .left
                switch align {
                case .left: paragraph.alignment = .left
                case .center: paragraph.alignment = .center
                case .right: paragraph.alignment = .right
                }

                appendInline(cellText, cache: cache, to: output, font: font, color: .labelColor, paragraph: paragraph)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
                ]))
            }
        }
    }

    private static func appendInline(_ text: String, cache: [String: [InlineRun]],
                                     to output: NSMutableAttributedString,
                                     font: NSFont, color: NSColor, paragraph: NSParagraphStyle,
                                     strikethrough: Bool = false) {
        var base: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ]
        if strikethrough {
            base[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        let runs = cache[text] ?? MarkdownParser.parseInline(text)
        for run in runs {
            var attributes = base
            var runFont = font
            if run.isCode {
                runFont = .monospacedSystemFont(ofSize: max(12, font.pointSize - 1.5), weight: .regular)
                attributes[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
            }
            if run.isBold {
                runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .boldFontMask)
            }
            if run.isItalic {
                runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .italicFontMask)
            }
            if run.isStrikethrough {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            attributes[.font] = runFont
            if let link = run.link {
                attributes[.link] = link
            }
            output.append(NSAttributedString(string: run.text, attributes: attributes))
        }
    }

    private static func tokenColor(for kind: CodeTokenKind) -> NSColor {
        switch kind {
        case .plain: .labelColor
        case .keyword: .systemPink
        case .string: .systemRed
        case .comment: .secondaryLabelColor
        case .number: .systemBlue
        case .typeName: .systemTeal
        }
    }

    private static func tokenFont(for kind: CodeTokenKind, base: NSFont) -> NSFont {
        switch kind {
        case .keyword: NSFont.monospacedSystemFont(ofSize: base.pointSize, weight: .semibold)
        case .comment: NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        default: base
        }
    }
}
