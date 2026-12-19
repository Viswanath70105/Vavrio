import Foundation

struct WritingStats: Equatable, Sendable {
    let words: Int
    let characters: Int
    let readingMinutes: Int
    let line: Int
    let column: Int
    let lineEnding: String

    var formattedSummary: String {
        let wordLabel = words == 1 ? "1 word" : "\(words) words"
        let readLabel = readingMinutes == 0 ? "0 min read" : "~\(readingMinutes) min read"
        return "\(wordLabel)  ·  \(readLabel)  ·  Ln \(line), Col \(column)  ·  UTF-8 \(lineEnding)"
    }

    static func compute(text: String, selectionLocation: Int) -> WritingStats {
        Index(text).stats(at: selectionLocation)
    }

    /// One scan per active revision. NSTextView selections use UTF-16 offsets.
    struct Index: Sendable {
        private let words: Int
        private let characters: Int
        private let length: Int
        private let lineEnding: String
        private let lineStarts: [Int]

        init(_ text: String) {
            var starts = [0]
            var offset = 0
            var count = 0
            var inWord = false
            var previousCR = false
            var ending = "LF"
            let spaces = CharacterSet.whitespacesAndNewlines
            for scalar in text.unicodeScalars {
                offset += scalar.utf16.count
                if scalar == "\r" {
                    if ending != "CRLF" { ending = "CR" }
                    starts.append(offset)
                } else if scalar == "\n" {
                    if previousCR {
                        starts[starts.count - 1] = offset
                        ending = "CRLF"
                    } else {
                        starts.append(offset)
                    }
                }
                previousCR = scalar == "\r"
                let isWord = !spaces.contains(scalar)
                if isWord && !inWord { count += 1 }
                inWord = isWord
            }
            words = count
            characters = text.count
            length = offset
            lineEnding = ending
            lineStarts = starts
        }

        func lineIndex(at offset: Int) -> Int {
            var low = 0
            var high = lineStarts.count
            while low + 1 < high {
                let mid = (low + high) / 2
                if lineStarts[mid] <= offset { low = mid } else { high = mid }
            }
            return low
        }

        var lineCount: Int { lineStarts.count }
        func start(ofLine index: Int) -> Int {
            lineStarts[min(max(0, index), lineStarts.count - 1)]
        }

        func stats(at location: Int) -> WritingStats {
            let offset = min(max(0, location), length)
            let index = lineIndex(at: offset)
            return WritingStats(words: words, characters: characters, readingMinutes: (words + 199) / 200,
                                line: index + 1, column: offset - lineStarts[index] + 1, lineEnding: lineEnding)
        }
    }
}

/// Serialize large scans so rapid changes cannot start overlapping document scans.
actor WritingStatsWorker {
    func index(_ text: String) throws -> WritingStats.Index {
        try Task.checkCancellation()
        return WritingStats.Index(text)
    }
}
