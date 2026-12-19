import Foundation

/// A source replacement and its resulting selection, both in AppKit UTF-16 coordinates.
struct MarkdownEdit {
    let range: NSRange
    let replacement: String
    let selection: NSRange

    enum Action: Equatable {
        case wrap(String), link, newLine, indent, outdent
    }

    // Indentation/quote prefix, list marker, optional task box.
    private static let prefix = try! NSRegularExpression(
        pattern: #"^([ \t]*(?:>[ \t]*)*)(?:([-+*]|[0-9]{1,6}[.)])[ \t]+(\[[ xX]\][ \t]+)?)?"#)
    private static let fences = try! NSRegularExpression(pattern: #"(?m)^\h*(?:`{3,}|~{3,})[^\r\n]*"#)

    static func make(_ action: Action, text: String, selection: NSRange) -> Self? {
        let source = text as NSString
        guard selection.location != NSNotFound, selection.location >= 0, selection.length >= 0,
              selection.location <= source.length, selection.length <= source.length - selection.location else { return nil }
        let lines = source.lineRange(for: selection)
        let edit: Self?
        switch action {
        case .wrap(let marker):
            let body = source.substring(with: selection)
            let n = marker.utf16.count
            guard n > 0, !body.contains(where: \.isNewline) else { return nil }
            let left = selection.location - n
            let end = NSMaxRange(selection)
            if left >= 0, end + n <= source.length,
               source.substring(with: NSRange(location: left, length: n)) == marker,
               source.substring(with: NSRange(location: end, length: n)) == marker,
               marker != "*" || left == 0 || source.character(at: left - 1) != 42 {
                edit = Self(range: NSRange(location: left, length: selection.length + 2 * n), replacement: body,
                            selection: NSRange(location: left, length: selection.length))
            } else if selection.length >= 2 * n, body.hasPrefix(marker), body.hasSuffix(marker),
                      marker != "*" || !body.hasPrefix("**") {
                let inner = NSRange(location: selection.location + n, length: selection.length - 2 * n)
                edit = Self(range: selection, replacement: source.substring(with: inner),
                            selection: NSRange(location: selection.location, length: inner.length))
            } else {
                edit = Self(range: selection, replacement: marker + body + marker,
                            selection: NSRange(location: selection.location + n, length: selection.length))
            }
        case .link:
            let body = source.substring(with: selection)
            guard !body.contains(where: \.isNewline) else { return nil }
            let isAddress = (body.hasPrefix("https://") || body.hasPrefix("http://")) && !body.contains(where: \.isWhitespace)
            let label = isAddress || body.isEmpty ? "Link" : body
            let url = isAddress ? body : "https://"
            let target = isAddress || body.isEmpty
                ? NSRange(location: selection.location + 1, length: label.utf16.count)
                : NSRange(location: selection.location + label.utf16.count + 3, length: url.utf16.count)
            edit = Self(range: selection, replacement: "[\(label)](\(url))", selection: target)
        case .newLine:
            guard selection.length == 0 else { return nil }
            edit = continuation(in: source, line: lines, caret: selection.location)
        case .indent, .outdent:
            edit = indentation(in: source, lines: lines, selection: selection, outdent: action == .outdent)
        }
        guard let edit, !intersectsFence(text, lines: lines) else { return nil }
        return edit
    }

    private static func continuation(in text: NSString, line: NSRange, caret: Int) -> Self? {
        var end = 0
        text.getLineStart(nil, end: nil, contentsEnd: &end, for: line)
        let content = NSRange(location: line.location, length: end - line.location)
        let string = text as String
        guard let match = prefix.firstMatch(in: string, range: content),
              caret >= NSMaxRange(match.range) else { return nil }
        let base = text.substring(with: match.range(at: 1))
        let marker = match.range(at: 2)
        guard marker.location != NSNotFound || base.contains(">") else { return nil }

        if end == NSMaxRange(match.range) {
            // Empty list items leave the surrounding quote intact. Remove only one quote level.
            let remaining: String
            if marker.location != NSNotFound {
                remaining = base.contains(">") ? base : ""
            } else if let last = base.lastIndex(of: ">") {
                remaining = String(base[..<last])
            } else { return nil }
            return Self(range: content, replacement: remaining,
                        selection: NSRange(location: line.location + remaining.utf16.count, length: 0))
        }

        var next = base
        if marker.location != NSNotFound {
            let token = text.substring(with: marker)
            if let number = Int(token.dropLast()), let delimiter = token.last {
                next += String(format: "%0*d", token.count - 1, number + 1) + String(delimiter)
            } else { next += token }
            next += match.range(at: 3).location == NSNotFound ? " " : " [ ] "
        }
        let newline: String
        if end < NSMaxRange(line) {
            newline = text.substring(with: NSRange(location: end, length: NSMaxRange(line) - end))
        } else if line.location > 0 && text.character(at: line.location - 1) == 13 {
            newline = "\r"
        } else if line.location >= 2 && text.substring(with: NSRange(location: line.location - 2, length: 2)) == "\r\n" {
            newline = "\r\n"
        } else { newline = "\n" }
        let insertion = newline + next
        return Self(range: NSRange(location: caret, length: 0), replacement: insertion,
                    selection: NSRange(location: caret + insertion.utf16.count, length: 0))
    }

    private static func indentation(in text: NSString, lines: NSRange, selection: NSRange, outdent: Bool) -> Self? {
        if selection.length == 0 {
            guard let match = prefix.firstMatch(in: text as String, range: lines),
                  match.range(at: 2).location != NSNotFound else { return nil }
        }
        var result = ""
        var position = lines.location
        var firstDelta = 0
        while position < NSMaxRange(lines) {
            let range = text.lineRange(for: NSRange(location: position, length: 0))
            let line = text.substring(with: range)
            let delta: Int
            if outdent {
                let remove = line.hasPrefix("  ") ? 2 : (line.hasPrefix(" ") || line.hasPrefix("\t") ? 1 : 0)
                result += line.dropFirst(remove)
                delta = -remove
            } else {
                result += "  " + line
                delta = 2
            }
            if position == lines.location { firstDelta = delta }
            position = NSMaxRange(range)
        }
        guard result.utf16.count != lines.length else { return nil }
        let target = selection.length == 0
            ? NSRange(location: max(lines.location, selection.location + firstDelta), length: 0)
            : NSRange(location: lines.location, length: result.utf16.count)
        return Self(range: lines, replacement: result, selection: target)
    }

    // Check current source, since delayed styling can still describe the previous revision.
    private static func intersectsFence(_ text: String, lines: NSRange) -> Bool {
        var open: (marker: Character, length: Int)?
        let scan = NSRange(location: 0, length: NSMaxRange(lines))
        for match in fences.matches(in: text, range: scan) {
            if match.range.location >= lines.location { return true }
            let line = (text as NSString).substring(with: match.range).trimmingCharacters(in: .whitespaces)
            if let current = open {
                if MarkdownParser.isFenceClose(line, marker: current.marker, minLength: current.length) { open = nil }
            } else if let fence = MarkdownParser.parseFenceOpen(line) {
                open = (fence.marker, fence.length)
            }
        }
        return open != nil
    }
}
