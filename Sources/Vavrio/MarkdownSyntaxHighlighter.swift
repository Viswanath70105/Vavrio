import AppKit

/// Lightweight, non-destructive live Markdown syntax highlighter for NSTextView.
/// Only mutates visual attributes inside beginEditing/endEditing so undo history is untouched.
@MainActor
enum MarkdownSyntaxHighlighter {
    static let baseFont = NSFont.systemFont(ofSize: 16)
    static let highlightCharacterLimit = 120_000

    private static let baseParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        return style
    }()

    static var baseTypingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: baseParagraphStyle
        ]
    }

    private static let inlineCodeRegex = try! NSRegularExpression(pattern: "`[^`\\n]+`")
    private static let boldRegex = try! NSRegularExpression(pattern: "(\\*\\*|__)(?=\\S)(.+?)(?<=\\S)\\1")
    private static let italicRegex = try! NSRegularExpression(pattern: "(?<![\\*_])([\\*_])(?![\\*_])(?=\\S)(.+?)(?<=\\S)(?<![\\*_])\\1(?![\\*_])")
    private static let strikeRegex = try! NSRegularExpression(pattern: "(~~)(?=\\S)(.+?)(?<=\\S)\\1")
    private static let linkRegex = try! NSRegularExpression(pattern: "(\\[)([^\\]\\n]+)(\\]\\()([^\\)\\n]+)(\\))")

    /// Returns whether later edits can be styled independently, one paragraph at a time.
    @discardableResult
    static func highlight(_ textView: WritingTextView, lines: NSRange? = nil, resetBase: Bool = false) -> Bool {
        guard let storage = textView.textStorage else { return false }
        let preferences = textView.preferences
        let codeFont = preferences.codeFont
        let baseFont = textView.usesWritingLayout ? preferences.font() : codeFont
        var attributes = baseTypingAttributes
        attributes[.font] = baseFont
        let style = NSMutableParagraphStyle()
        style.lineSpacing = CGFloat(preferences.spacing)
        attributes[.paragraphStyle] = style
        textView.typingAttributes = attributes
        guard storage.length > 0 else { return true }

        let fullText = storage.string as NSString
        var limit = lines.map(NSMaxRange) ?? min(storage.length, highlightCharacterLimit)
        if limit > 0, limit < storage.length, UTF16.isLeadSurrogate(fullText.character(at: limit - 1)) { limit -= 1 }
        let baseRange = lines ?? NSRange(location: 0, length: resetBase ? storage.length : limit)
        let syntaxColor = NSColor.tertiaryLabelColor
        let codeBG = NSColor.labelColor.withAlphaComponent(0.08)
        let fenceBG = NSColor.labelColor.withAlphaComponent(0.05)

        storage.beginEditing()
        storage.setAttributes(attributes, range: baseRange)

        var inFence = false
        var fenceMarker: Character = "`"
        var fenceLength = 3

        var canStyleLocally = storage.length <= highlightCharacterLimit
        var position = lines?.location ?? 0
        while position < limit {
            let lineRange = fullText.lineRange(for: NSRange(location: position, length: 0))
            let clippedLength = min(lineRange.length, limit - lineRange.location)
            let clippedRange = NSRange(location: lineRange.location, length: clippedLength)
            let rawLine = fullText.substring(with: clippedRange)
            let lineNoNewline = rawLine.trimmingCharacters(in: .newlines)
            let trimmed = lineNoNewline.trimmingCharacters(in: .whitespaces)

            // Fenced code blocks
            if !inFence, let first = trimmed.first, (first == "`" || first == "~") {
                let count = trimmed.prefix { $0 == first }.count
                if count >= 3 {
                    inFence = true
                    canStyleLocally = false
                    fenceMarker = first
                    fenceLength = count
                    storage.addAttributes([
                        .foregroundColor: syntaxColor,
                        .font: codeFont, .backgroundColor: fenceBG
                    ], range: clippedRange)
                    position = NSMaxRange(lineRange)
                    continue
                }
            } else if inFence {
                storage.addAttributes([
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: codeFont, .backgroundColor: fenceBG
                ], range: clippedRange)
                let closeCount = trimmed.prefix { $0 == fenceMarker }.count
                if closeCount >= fenceLength && trimmed.dropFirst(closeCount).trimmingCharacters(in: .whitespaces).isEmpty {
                    storage.addAttribute(.foregroundColor, value: syntaxColor, range: clippedRange)
                    inFence = false
                }
                position = NSMaxRange(lineRange)
                continue
            }

            // ATX Headings
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).hasPrefix(" ") {
                let sizes: [CGFloat] = textView.usesWritingLayout
                    ? [24, 20, 18, 17, 16, 16] : [18, 16, 15, 14.5, 14, 14]
                let weight: NSFont.Weight = hashes <= 2 ? .bold : .semibold
                let size = sizes[hashes - 1] + CGFloat(preferences.size - 16)
                let headingFont = textView.usesWritingLayout
                    ? preferences.font(offset: size - CGFloat(preferences.size), weight: weight)
                    : NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 2
                paragraph.paragraphSpacing = 5
                storage.addAttributes([.font: headingFont, .paragraphStyle: paragraph], range: clippedRange)
                if let hashRange = rangeOfPrefix(in: fullText, lineRange: clippedRange, prefixLength: hashes + 1) {
                    storage.addAttribute(.foregroundColor, value: syntaxColor, range: hashRange)
                }
                applyInline(in: storage, line: rawLine, offset: position, codeFont: codeFont, baseFont: headingFont, syntaxColor: syntaxColor, codeBG: codeBG)
                position = NSMaxRange(lineRange)
                continue
            }

            // Thematic break
            if let first = trimmed.first, first == "-" || first == "*" || first == "_",
               trimmed.allSatisfy({ $0 == first || $0.isWhitespace }), trimmed.filter({ $0 == first }).count >= 3 {
                storage.addAttribute(.foregroundColor, value: syntaxColor, range: clippedRange)
                position = NSMaxRange(lineRange)
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: clippedRange)
                let leadingSpaces = lineNoNewline.prefix { $0 == " " || $0 == "\t" }.count
                var markerLen = 0
                for ch in lineNoNewline.dropFirst(leadingSpaces) {
                    if ch == ">" || ch == " " { markerLen += 1 } else { break }
                }
                let markerRange = NSRange(location: clippedRange.location + leadingSpaces, length: min(markerLen, clippedRange.length - leadingSpaces))
                if markerRange.length > 0 {
                    storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.75), range: markerRange)
                }
                applyInline(in: storage, line: rawLine, offset: position, codeFont: codeFont, baseFont: baseFont, syntaxColor: syntaxColor, codeBG: codeBG)
                position = NSMaxRange(lineRange)
                continue
            }

            // List items & tasks
            let leadingSpaces = lineNoNewline.prefix { $0 == " " || $0 == "\t" }.count
            let afterIndent = lineNoNewline.dropFirst(leadingSpaces)
            if afterIndent.hasPrefix("- ") || afterIndent.hasPrefix("* ") || afterIndent.hasPrefix("+ ") {
                let body = afterIndent.dropFirst(2)
                var markerLen = 2
                var checkedTask = false
                if body.hasPrefix("[ ] ") {
                    markerLen = 6
                } else if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
                    markerLen = 6
                    checkedTask = true
                }
                let markerRange = NSRange(location: clippedRange.location + leadingSpaces, length: min(markerLen, clippedRange.length - leadingSpaces))
                if markerRange.length > 0 {
                    storage.addAttribute(.foregroundColor, value: checkedTask ? NSColor.systemGreen : NSColor.controlAccentColor.withAlphaComponent(0.8), range: markerRange)
                }
                if textView.usesWritingLayout {
                    indentContinuation(storage, font: baseFont, spacing: style.lineSpacing, line: clippedRange, prefix: lineNoNewline.prefix(leadingSpaces + markerLen))
                }
                if checkedTask {
                    let bodyStart = NSMaxRange(markerRange)
                    let bodyLen = NSMaxRange(clippedRange) - bodyStart
                    if bodyLen > 0 {
                        storage.addAttributes([
                            .foregroundColor: NSColor.secondaryLabelColor,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue
                        ], range: NSRange(location: bodyStart, length: bodyLen))
                    }
                }
                applyInline(in: storage, line: rawLine, offset: position, codeFont: codeFont, baseFont: baseFont, syntaxColor: syntaxColor, codeBG: codeBG)
                position = NSMaxRange(lineRange)
                continue
            }

            let digits = afterIndent.prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty && digits.count <= 6 {
                let afterDigits = afterIndent.dropFirst(digits.count)
                if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                    let markerLen = digits.count + 2
                    if textView.usesWritingLayout {
                        indentContinuation(storage, font: baseFont, spacing: style.lineSpacing, line: clippedRange, prefix: lineNoNewline.prefix(leadingSpaces + markerLen))
                    }
                    let markerRange = NSRange(location: clippedRange.location + leadingSpaces, length: min(markerLen, clippedRange.length - leadingSpaces))
                    if markerRange.length > 0 {
                        storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.8), range: markerRange)
                    }
                }
            }

            applyInline(in: storage, line: rawLine, offset: position, codeFont: codeFont, baseFont: baseFont, syntaxColor: syntaxColor, codeBG: codeBG)
            position = NSMaxRange(lineRange)
        }

        storage.endEditing()
        return canStyleLocally
    }

    private static func rangeOfPrefix(in text: NSString, lineRange: NSRange, prefixLength: Int) -> NSRange? {
        let line = text.substring(with: lineRange)
        let leading = line.prefix { $0 == " " || $0 == "\t" }.count
        let start = lineRange.location + leading
        let len = min(prefixLength, NSMaxRange(lineRange) - start)
        return len > 0 ? NSRange(location: start, length: len) : nil
    }

    private static func indentContinuation(_ storage: NSTextStorage, font: NSFont, spacing: CGFloat, line: NSRange, prefix: Substring) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = spacing
        paragraph.paragraphSpacing = 2
        paragraph.headIndent = min(80, (String(prefix) as NSString).size(withAttributes: [.font: font]).width)
        storage.addAttribute(.paragraphStyle, value: paragraph, range: line)
    }

    private static func applyInline(in storage: NSTextStorage, line: String, offset: Int,
                                    codeFont: NSFont, baseFont: NSFont, syntaxColor: NSColor, codeBG: NSColor) {
        // Match just this line. Bridging the whole document for each expression is expensive.
        let range = NSRange(location: 0, length: line.utf16.count)
        let emphasis = line.contains("*") || line.contains("_")
        func matches(_ regex: NSRegularExpression, when enabled: Bool) -> [NSTextCheckingResult] {
            guard enabled else { return [] }
            return regex.matches(in: line, range: range).map { $0.adjustingRanges(offset: offset) }
        }

        for match in matches(boldRegex, when: emphasis) {
            storage.addAttribute(.font, value: NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask), range: match.range(at: 2))
            let openDelim = match.range(at: 1)
            let closeDelim = NSRange(location: NSMaxRange(match.range) - openDelim.length, length: openDelim.length)
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: openDelim)
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: closeDelim)
        }

        for match in matches(italicRegex, when: emphasis) {
            storage.addAttribute(.font, value: NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask), range: match.range(at: 2))
            let openDelim = match.range(at: 1)
            let closeDelim = NSRange(location: NSMaxRange(match.range) - openDelim.length, length: openDelim.length)
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: openDelim)
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: closeDelim)
        }

        for match in matches(strikeRegex, when: line.contains("~~")) {
            storage.addAttributes([
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .foregroundColor: NSColor.secondaryLabelColor
            ], range: match.range(at: 2))
            let openDelim = match.range(at: 1)
            let closeDelim = NSRange(location: NSMaxRange(match.range) - openDelim.length, length: openDelim.length)
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: openDelim)
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: closeDelim)
        }

        for match in matches(linkRegex, when: line.contains("](")) {
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: match.range(at: 1))
            storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: match.range(at: 2))
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: match.range(at: 3))
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range(at: 4))
            storage.addAttribute(.foregroundColor, value: syntaxColor, range: match.range(at: 5))
        }

        for match in matches(inlineCodeRegex, when: line.contains("`")) {
            let full = match.range
            storage.addAttributes([
                .font: codeFont, .backgroundColor: codeBG,
                .foregroundColor: NSColor.systemPink
            ], range: full)
            if full.length >= 2 {
                storage.addAttribute(.foregroundColor, value: syntaxColor, range: NSRange(location: full.location, length: 1))
                storage.addAttribute(.foregroundColor, value: syntaxColor, range: NSRange(location: NSMaxRange(full) - 1, length: 1))
            }
        }
    }
}
