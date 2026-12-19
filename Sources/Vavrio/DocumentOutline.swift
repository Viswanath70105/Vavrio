import Foundation

struct DocumentOutline: Sendable {
    struct Heading: Sendable {
        let title: String
        let level: Int
        let line: Int
        let parent: Int?
        let key: String
        var words: Int
    }
    private(set) var headings: [Heading] = []
    private(set) var words = 0
    private(set) var paragraphs = 0
    private(set) var sentences = 0
    let characters: Int
    let nonspace: Int

    init(_ source: String) {
        characters = source.count
        nonspace = source.lazy.filter { !$0.isWhitespace }.count
        let parsed = MarkdownParser.parseDocument(source)
        var path: [Int] = []
        var occurrences: [String: Int] = [:]
        func runs(_ text: String) -> [InlineRun] { parsed.inlineCache[text] ?? [] }
        for block in parsed.blocks {
            let parts: [String]
            switch block {
            case let .heading(level, text, line):
                while let last = path.last, headings[last].level >= level { path.removeLast() }
                let name = runs(text).map(\.text).joined()
                let id = "\(level):\(name)"
                occurrences[id, default: 0] += 1
                headings.append(Heading(title: name.isEmpty ? text : name, level: level, line: line,
                                        parent: path.last, key: "\(occurrences[id]!):\(id)", words: 0))
                path.append(headings.count - 1)
                parts = [text]
            case .paragraph(let text, _), .blockquote(_, let text, _), .listItem(_, _, let text, _):
                paragraphs += 1
                parts = [text]
            case .table(let headers, _, let rows, _): parts = headers + rows.flatMap { $0 }
            default: continue
            }
            for part in parts {
                let prose = runs(part).map { $0.isCode ? " " : $0.text }.joined()
                var count = 0
                prose.enumerateSubstrings(in: prose.startIndex..., options: [.byWords, .substringNotRequired]) { _,_,_,_ in count += 1 }
                guard count > 0 else { continue }
                words += count
                for index in path { headings[index].words += count }
                var sentenceCount = 0
                prose.enumerateSubstrings(in: prose.startIndex..., options: [.bySentences, .substringNotRequired]) { _,_,_,_ in sentenceCount += 1 }
                sentences += sentenceCount
            }
        }
    }

    func current(_ line: Int) -> Int? {
        var low = 0, high = headings.count
        while low < high {
            let mid = (low + high) / 2
            if headings[mid].line <= line { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    func rows(query: String, folded: Set<String>) -> [Int] {
        var hidden = Set<Int>()
        return headings.indices.filter { i in
            let h = headings[i]
            if !query.isEmpty { return h.title.localizedStandardContains(query) }
            if let parent = h.parent, hidden.contains(parent) || folded.contains(headings[parent].key) {
                hidden.insert(i)
                return false
            }
            return true
        }
    }

    var summary: String {
        """
        \(words) words
        \(characters) characters
        \(nonspace) excluding whitespace
        \(paragraphs) paragraphs
        \(sentences) sentences
        \(headings.count) headings
        \((words + 219) / 220) min reading
        \((words + 139) / 140) min speaking
        """
    }
}

// Serialize analyses so rapid edits cannot launch concurrent full-document parses.
actor OutlineWorker {
    func analyze(_ source: String) throws -> DocumentOutline {
        try Task.checkCancellation()
        return DocumentOutline(source)
    }
}
