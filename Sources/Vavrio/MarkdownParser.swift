import Foundation

enum MarkdownFileType {
    static let extensions: Set<String> = ["md", "markdown"]

    static func isMarkdownExtension(_ ext: String) -> Bool {
        extensions.contains(ext.lowercased())
    }

    static func isMarkdownURL(_ url: URL) -> Bool {
        isMarkdownExtension(url.pathExtension)
    }
}

enum TableAlignment: Sendable, Equatable {
    case left, center, right
}

enum ListItemKind: Sendable, Equatable {
    case bullet
    case ordered(String)
    case task(checked: Bool)
}

enum CodeTokenKind: Sendable, Equatable {
    case plain, keyword, string, comment, number, typeName
}

struct CodeToken: Sendable, Equatable {
    let text: String
    let kind: CodeTokenKind
}

struct InlineRun: Sendable, Equatable {
    let text: String
    let isBold: Bool
    let isItalic: Bool
    let isCode: Bool
    let isStrikethrough: Bool
    let link: URL?
}

enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String, sourceLine: Int)
    case paragraph(text: String, sourceLine: Int)
    case codeBlock(language: String?, lines: [[CodeToken]], sourceLine: Int)
    case blockquote(depth: Int, text: String, sourceLine: Int)
    case listItem(kind: ListItemKind, indentLevel: Int, text: String, sourceLine: Int)
    case table(headers: [String], alignments: [TableAlignment], rows: [[String]], sourceLine: Int)
    case thematicBreak(sourceLine: Int)
    case emptyLine(sourceLine: Int)

    var sourceLine: Int {
        switch self {
        case .heading(_, _, let line),
             .paragraph(_, let line),
             .codeBlock(_, _, let line),
             .blockquote(_, _, let line),
             .listItem(_, _, _, let line),
             .table(_, _, _, let line),
             .thematicBreak(let line),
             .emptyLine(let line):
            return line
        }
    }
}

struct ParsedMarkdownDocument: Sendable {
    let blocks: [MarkdownBlock]
    let totalLines: Int
    /// Pre-parsed inline runs keyed by source text so AttributedString(markdown:)
    /// runs off the main actor rather than during AppKit rendering.
    let inlineCache: [String: [InlineRun]]
}

/// Pure Foundation Markdown block parser and lightweight syntax tokenizer.
/// Independent of AppKit so parsing and highlighting run off the main actor.
enum MarkdownParser {
    static let characterLimit = 200_000

    static func parse(_ source: String) -> [MarkdownBlock] {
        parseLines(source).blocks
    }

    static func parseDocument(_ source: String) -> ParsedMarkdownDocument {
        let (blocks, totalLines) = parseLines(source)
        var inlineCache: [String: [InlineRun]] = [:]
        func cache(_ text: String) {
            guard !text.isEmpty, inlineCache[text] == nil else { return }
            inlineCache[text] = parseInline(text)
        }
        for block in blocks {
            switch block {
            case .heading(_, let text, _),
                 .paragraph(let text, _),
                 .blockquote(_, let text, _),
                 .listItem(_, _, let text, _):
                cache(text)
            case .table(let headers, _, let rows, _):
                for cell in headers { cache(cell) }
                for row in rows { for cell in row { cache(cell) } }
            case .codeBlock, .thematicBreak, .emptyLine:
                break
            }
        }
        return ParsedMarkdownDocument(blocks: blocks, totalLines: totalLines, inlineCache: inlineCache)
    }

    static func parseInline(_ text: String) -> [InlineRun] {
        guard let inline = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return [InlineRun(text: text, isBold: false, isItalic: false, isCode: false, isStrikethrough: false, link: nil)]
        }
        var runs: [InlineRun] = []
        for run in inline.runs {
            let intent = run.inlinePresentationIntent
            let link: URL? = if let url = run.link, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                url
            } else {
                nil
            }
            runs.append(InlineRun(
                text: String(inline[run.range].characters),
                isBold: intent?.contains(.stronglyEmphasized) ?? false,
                isItalic: intent?.contains(.emphasized) ?? false,
                isCode: intent?.contains(.code) ?? false,
                isStrikethrough: intent?.contains(.strikethrough) ?? false,
                link: link
            ))
        }
        return runs
    }

    private static func parseLines(_ source: String) -> (blocks: [MarkdownBlock], totalLines: Int) {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        blocks.reserveCapacity(rawLines.count)

        func isBlockStart(at idx: Int) -> Bool {
            let raw = rawLines[idx]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return true }
            if parseFenceOpen(trimmed) != nil { return true }
            if parseHeading(trimmed) != nil { return true }
            if isThematicBreak(trimmed) { return true }
            if idx + 1 < rawLines.count,
               let headers = parseTableCells(trimmed),
               parseTableSeparator(rawLines[idx + 1].trimmingCharacters(in: .whitespaces), expectedColumns: headers.count) != nil {
                return true
            }
            if parseBlockquote(trimmed) != nil { return true }
            if parseListItem(raw) != nil { return true }
            return false
        }

        var index = 0
        while index < rawLines.count {
            let raw = rawLines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            // Fenced code block (``` or ~~~)
            if let fence = parseFenceOpen(trimmed) {
                let startLine = index
                index += 1
                var codeLines: [String] = []
                while index < rawLines.count {
                    let candidate = rawLines[index].trimmingCharacters(in: .whitespaces)
                    if isFenceClose(candidate, marker: fence.marker, minLength: fence.length) {
                        index += 1
                        break
                    }
                    codeLines.append(rawLines[index])
                    index += 1
                }
                let highlighted = CodeSyntaxHighlighter.highlight(lines: codeLines, language: fence.language)
                blocks.append(.codeBlock(language: fence.language, lines: highlighted, sourceLine: startLine))
                continue
            }

            // Empty line
            if trimmed.isEmpty {
                blocks.append(.emptyLine(sourceLine: index))
                index += 1
                continue
            }

            // ATX Heading (# .. ######)
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text, sourceLine: index))
                index += 1
                continue
            }

            // Thematic break (---, ***, ___)
            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak(sourceLine: index))
                index += 1
                continue
            }

            // Pipe table (header + delimiter row + 0..N body rows)
            if index + 1 < rawLines.count,
               let headers = parseTableCells(trimmed),
               let alignments = parseTableSeparator(rawLines[index + 1].trimmingCharacters(in: .whitespaces), expectedColumns: headers.count) {
                let startLine = index
                index += 2
                var rows: [[String]] = []
                while index < rawLines.count {
                    let rowLine = rawLines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|"),
                          let cells = parseTableCells(rowLine) else { break }
                    rows.append(normalizeRow(cells, columnCount: headers.count))
                    index += 1
                }
                blocks.append(.table(headers: headers, alignments: alignments, rows: rows, sourceLine: startLine))
                continue
            }

            // Blockquote (> or >> or > >)
            if let quote = parseBlockquote(trimmed) {
                blocks.append(.blockquote(depth: quote.depth, text: quote.text, sourceLine: index))
                index += 1
                continue
            }

            // List item (task, bullet, or ordered) with indentation depth
            if let listItem = parseListItem(raw) {
                blocks.append(.listItem(kind: listItem.kind, indentLevel: listItem.indent, text: listItem.text, sourceLine: index))
                index += 1
                continue
            }

            // Plain paragraph: join consecutive soft-wrapped lines into one paragraph block.
            let startLine = index
            var combined = ""
            while index < rawLines.count {
                let currentRaw = rawLines[index]
                let currentTrimmed = currentRaw.trimmingCharacters(in: .whitespaces)
                if index > startLine, isBlockStart(at: index) { break }
                if combined.isEmpty {
                    combined = currentTrimmed
                } else {
                    let previousRaw = rawLines[index - 1]
                    if previousRaw.hasSuffix("  ") {
                        combined += "\n" + currentTrimmed
                    } else if previousRaw.hasSuffix("\\") {
                        combined.removeLast()
                        combined += "\n" + currentTrimmed
                    } else {
                        combined += " " + currentTrimmed
                    }
                }
                index += 1
            }
            blocks.append(.paragraph(text: combined, sourceLine: startLine))
        }
        return (blocks, rawLines.count)
    }

    private static func parseFenceOpen(_ line: String) -> (marker: Character, length: Int, language: String?)? {
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        let count = line.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        let info = line.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        let lang = info.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        return (first, count, lang?.isEmpty == true ? nil : lang)
    }

    private static func isFenceClose(_ line: String, marker: Character, minLength: Int) -> Bool {
        let count = line.prefix { $0 == marker }.count
        return count >= minLength && line.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).hasPrefix(" ") else { return nil }
        let body = line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces)
        return (hashes, body)
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let compact = line.filter { !$0.isWhitespace }
        guard compact.count >= 3, let first = compact.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func parseBlockquote(_ line: String) -> (depth: Int, text: String)? {
        guard line.hasPrefix(">") else { return nil }
        var rest = line[...]
        var depth = 0
        while rest.hasPrefix(">") {
            depth += 1
            rest = rest.dropFirst()
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
        }
        return (min(depth, 6), String(rest))
    }

    private static func parseListItem(_ raw: String) -> (kind: ListItemKind, indent: Int, text: String)? {
        var spaces = 0
        var idx = raw.startIndex
        while idx < raw.endIndex {
            let ch = raw[idx]
            if ch == " " { spaces += 1 }
            else if ch == "\t" { spaces += 2 }
            else { break }
            idx = raw.index(after: idx)
        }
        let rest = raw[idx...]
        let indent = min(spaces / 2, 6)

        // Unordered or task list
        for prefix in ["- ", "* ", "+ "] {
            if rest.hasPrefix(prefix) {
                let body = rest.dropFirst(2)
                if body.hasPrefix("[ ] ") {
                    return (.task(checked: false), indent, String(body.dropFirst(4)))
                }
                if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
                    return (.task(checked: true), indent, String(body.dropFirst(4)))
                }
                return (.bullet, indent, String(body))
            }
        }

        // Ordered list (e.g. "1. item" or "2) item")
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty && digits.count <= 6 {
            let afterDigits = rest.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                let delimiter = afterDigits.first!
                let body = afterDigits.dropFirst(2)
                return (.ordered("\(digits)\(delimiter)"), indent, String(body))
            }
        }
        return nil
    }

    private static func parseTableCells(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        var body = line[...]
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in body {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        guard cells.count >= 2 else { return nil }
        return cells
    }

    private static func parseTableSeparator(_ line: String, expectedColumns: Int) -> [TableAlignment]? {
        guard let cells = parseTableCells(line), cells.count == expectedColumns else { return nil }
        var alignments: [TableAlignment] = []
        alignments.reserveCapacity(cells.count)
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let startsColon = trimmed.hasPrefix(":")
            let endsColon = trimmed.hasSuffix(":")
            var dashes = trimmed[...]
            if startsColon { dashes = dashes.dropFirst() }
            if endsColon, !dashes.isEmpty { dashes = dashes.dropLast() }
            guard dashes.count >= 3, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon { alignments.append(.center) }
            else if endsColon { alignments.append(.right) }
            else { alignments.append(.left) }
        }
        return alignments
    }

    private static func normalizeRow(_ cells: [String], columnCount: Int) -> [String] {
        if cells.count == columnCount { return cells }
        if cells.count > columnCount { return Array(cells.prefix(columnCount)) }
        return cells + Array(repeating: "", count: columnCount - cells.count)
    }
}

/// Lightweight, zero-dependency syntax tokenizer for fenced code blocks.
enum CodeSyntaxHighlighter {
    private static let swiftKeywords: Set<String> = [
        "actor", "as", "async", "await", "break", "case", "catch", "class", "continue",
        "default", "defer", "do", "else", "enum", "extension", "false", "final", "for",
        "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "let",
        "mutating", "nil", "nonisolated", "open", "override", "private", "protocol",
        "public", "repeat", "return", "self", "Self", "some", "static", "struct",
        "super", "switch", "throw", "throws", "true", "try", "typealias", "var", "weak", "where", "while"
    ]
    private static let pythonKeywords: Set<String> = [
        "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
        "del", "elif", "else", "except", "False", "finally", "for", "from", "global",
        "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass",
        "raise", "return", "True", "try", "while", "with", "yield"
    ]
    private static let jsKeywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "default",
        "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for",
        "from", "function", "if", "implements", "import", "in", "instanceof", "interface",
        "let", "new", "null", "of", "private", "protected", "public", "readonly", "return",
        "static", "super", "switch", "this", "throw", "true", "try", "type", "typeof",
        "undefined", "var", "void", "while", "yield"
    ]
    private static let shellKeywords: Set<String> = [
        "case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function",
        "if", "in", "local", "return", "set", "then", "unset", "until", "while"
    ]
    private static let sqlKeywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
        "CREATE", "TABLE", "ALTER", "DROP", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "AS",
        "AND", "OR", "NOT", "NULL", "ORDER", "BY", "GROUP", "HAVING", "LIMIT", "DISTINCT",
        "select", "from", "where", "insert", "into", "values", "update", "set", "delete",
        "create", "table", "alter", "drop", "join", "left", "right", "inner", "on", "as",
        "and", "or", "not", "null", "order", "by", "group", "having", "limit", "distinct"
    ]
    private static let genericKeywords: Set<String> = [
        "async", "await", "bool", "break", "case", "catch", "class", "const", "continue",
        "default", "do", "else", "enum", "export", "false", "fn", "for", "func", "function",
        "if", "import", "in", "int", "let", "match", "new", "nil", "null", "private",
        "pub", "public", "return", "self", "static", "struct", "switch", "this", "throw",
        "true", "try", "type", "var", "void", "while"
    ]

    static func highlight(lines: [String], language: String?) -> [[CodeToken]] {
        let lang = language?.lowercased() ?? ""
        let keywords: Set<String>
        let hashComment: Bool
        let slashComment: Bool
        let dashComment: Bool

        switch lang {
        case "swift":
            keywords = swiftKeywords; hashComment = false; slashComment = true; dashComment = false
        case "python", "py":
            keywords = pythonKeywords; hashComment = true; slashComment = false; dashComment = false
        case "js", "javascript", "ts", "typescript", "jsx", "tsx":
            keywords = jsKeywords; hashComment = false; slashComment = true; dashComment = false
        case "sh", "bash", "zsh", "shell":
            keywords = shellKeywords; hashComment = true; slashComment = false; dashComment = false
        case "sql":
            keywords = sqlKeywords; hashComment = false; slashComment = false; dashComment = true
        case "json":
            keywords = ["true", "false", "null"]; hashComment = false; slashComment = false; dashComment = false
        default:
            keywords = genericKeywords; hashComment = (lang == "yaml" || lang == "yml" || lang == "toml" || lang == "ruby" || lang == "rb"); slashComment = true; dashComment = false
        }

        return lines.map { tokenizeLine($0, keywords: keywords, hashComment: hashComment, slashComment: slashComment, dashComment: dashComment) }
    }

    private static func tokenizeLine(_ line: String, keywords: Set<String>,
                                     hashComment: Bool, slashComment: Bool, dashComment: Bool) -> [CodeToken] {
        guard !line.isEmpty else { return [] }
        var tokens: [CodeToken] = []
        let chars = Array(line)
        var i = 0

        func append(_ text: String, _ kind: CodeTokenKind) {
            if let last = tokens.last, last.kind == kind {
                tokens[tokens.count - 1] = CodeToken(text: last.text + text, kind: kind)
            } else {
                tokens.append(CodeToken(text: text, kind: kind))
            }
        }

        while i < chars.count {
            let ch = chars[i]

            // Line comments
            if (slashComment && ch == "/" && i + 1 < chars.count && chars[i + 1] == "/") ||
               (hashComment && ch == "#") ||
               (dashComment && ch == "-" && i + 1 < chars.count && chars[i + 1] == "-") {
                append(String(chars[i...]), .comment)
                break
            }

            // Strings ("..." or '...')
            if ch == "\"" || ch == "'" {
                let quote = ch
                var end = i + 1
                var escaped = false
                while end < chars.count {
                    let c = chars[end]
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == quote { end += 1; break }
                    end += 1
                }
                append(String(chars[i..<end]), .string)
                i = end
                continue
            }

            // Numbers
            if ch.isASCII && ch.isNumber && (i == 0 || !(chars[i - 1].isLetter || chars[i - 1] == "_")) {
                var end = i + 1
                while end < chars.count {
                    let c = chars[end]
                    if (c.isASCII && (c.isNumber || c == "." || c == "_" || c == "x" || c == "X")) ||
                       ("abcdefABCDEF".contains(c) && end > i + 1 && (chars[i + 1] == "x" || chars[i + 1] == "X")) {
                        end += 1
                    } else { break }
                }
                append(String(chars[i..<end]), .number)
                i = end
                continue
            }

            // Identifiers, keywords, and PascalCase type names
            if ch.isLetter || ch == "_" || ch == "@" {
                var end = i + 1
                while end < chars.count && (chars[end].isLetter || chars[end].isNumber || chars[end] == "_") {
                    end += 1
                }
                let word = String(chars[i..<end])
                if ch == "@" || keywords.contains(word) {
                    append(word, .keyword)
                } else if let first = word.first, first.isUppercase, word.count > 1 {
                    append(word, .typeName)
                } else {
                    append(word, .plain)
                }
                i = end
                continue
            }

            append(String(ch), .plain)
            i += 1
        }
        return tokens
    }
}
