import AppKit
import Testing
@testable import Vavrio

@Suite(.serialized)
@MainActor
struct MarkdownReaderTests {
    @Test func parsesTablesOrderedNestedListsBlockquotesAndCodeBlocks() {
        let markdown = """
        # Title

        | Name | Count | Align |
        | :--- | :---: | ---: |
        | Alpha | 10 | right |
        | Beta | 20 | end |

        1. First item
          - Nested bullet
            - [ ] Subtask open
            - [x] Subtask done

        > Outer quote
        >> Nested quote

        ```swift
        // greeting
        let count = 42
        let text = "hello"
        ```
        """
        let blocks = MarkdownParser.parse(markdown)

        let table = blocks.first {
            if case .table = $0 { return true }
            return false
        }
        #expect(table == .table(
            headers: ["Name", "Count", "Align"],
            alignments: [.left, .center, .right],
            rows: [["Alpha", "10", "right"], ["Beta", "20", "end"]],
            sourceLine: 2
        ))

        let listKinds: [(ListItemKind, Int, String)] = blocks.compactMap {
            if case .listItem(let kind, let indent, let text, _) = $0 { return (kind, indent, text) }
            return nil
        }
        #expect(listKinds.count == 4)
        #expect(listKinds[0].0 == .ordered("1.") && listKinds[0].1 == 0)
        #expect(listKinds[1].0 == .bullet && listKinds[1].1 == 1)
        #expect(listKinds[2].0 == .task(checked: false) && listKinds[2].1 == 2)
        #expect(listKinds[3].0 == .task(checked: true) && listKinds[3].1 == 2)

        let quotes: [(Int, String)] = blocks.compactMap {
            if case .blockquote(let depth, let text, _) = $0 { return (depth, text) }
            return nil
        }
        #expect(quotes.count == 2)
        #expect(quotes[0].0 == 1 && quotes[0].1 == "Outer quote")
        #expect(quotes[1].0 == 2 && quotes[1].1 == "Nested quote")

        let codeBlock = blocks.compactMap { block -> (String?, [[CodeToken]])? in
            if case .codeBlock(let lang, let lines, _) = block { return (lang, lines) }
            return nil
        }.first
        #expect(codeBlock?.0 == "swift")
        #expect(codeBlock?.1.count == 3)
        #expect(codeBlock?.1[0].first?.kind == .comment)
        #expect(codeBlock?.1[1].contains(where: { $0.text == "let" && $0.kind == .keyword }) == true)
        #expect(codeBlock?.1[1].contains(where: { $0.text == "42" && $0.kind == .number }) == true)
        #expect(codeBlock?.1[2].contains(where: { $0.text == "\"hello\"" && $0.kind == .string }) == true)
    }

    @Test func rendersNativeTableBlocksAndSyntaxColors() throws {
        _ = NSApplication.shared
        let markdown = """
        | Col A | Col B |
        | --- | ---: |
        | **One** | `two` |

        ```python
        # note
        def run():
            return "ok"
        ```
        """
        let rendered = MarkdownReader.render(markdown)
        let nsString = rendered.string as NSString

        let headerRange = nsString.range(of: "Col A")
        #expect(headerRange.location != NSNotFound)
        let headerParagraph = try #require(rendered.attribute(.paragraphStyle, at: headerRange.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(headerParagraph.textBlocks.first is NSTextTableBlock)

        let rightColRange = nsString.range(of: "Col B")
        let rightParagraph = try #require(rendered.attribute(.paragraphStyle, at: rightColRange.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(rightParagraph.alignment == .right)

        #expect(rendered.string.contains("PYTHON"))
        let defRange = nsString.range(of: "def")
        let defColor = try #require(rendered.attribute(.foregroundColor, at: defRange.location, effectiveRange: nil) as? NSColor)
        #expect(defColor == .systemPink)
    }

    @Test func viewModesAndScrollSyncWorkCleanly() async throws {
        _ = NSApplication.shared
        let controller = EditorWindowController()
        defer { controller.window?.orderOut(nil) }

        #expect(controller.viewMode == .source)
        controller.cycleViewMode(nil)
        #expect(controller.viewMode == .split)
        controller.cycleViewMode(nil)
        #expect(controller.viewMode == .reader)
        controller.cycleViewMode(nil)
        #expect(controller.viewMode == .source)

        controller.toggleReader(nil)
        #expect(controller.viewMode == .split)
        controller.toggleReader(nil)
        #expect(controller.viewMode == .source)

        #expect(controller.syncScrollEnabled)
        controller.toggleSyncScroll(nil)
        #expect(!controller.syncScrollEnabled)
        controller.toggleSyncScroll(nil)
        #expect(controller.syncScrollEnabled)
    }

    @Test func mergesSoftWrappedParagraphsAndPreservesHardLineBreaks() {
        let markdown = """
        First line of a wrapped
        paragraph continues here.

        Line with two spaces\u{20}\u{20}
        forces a break.
        Line with backslash\\
        also breaks.
        """
        let blocks = MarkdownParser.parse(markdown)
        let paragraphs: [String] = blocks.compactMap {
            if case .paragraph(let text, _) = $0 { return text }
            return nil
        }
        #expect(paragraphs == [
            "First line of a wrapped paragraph continues here.",
            "Line with two spaces\nforces a break. Line with backslash\nalso breaks."
        ])
    }

    @Test func rendersNativeThematicBreakAndBuildsSourceLineAnchors() throws {
        _ = NSApplication.shared
        let markdown = """
        # Intro

        ---

        Body text
        """
        let parsed = MarkdownParser.parseDocument(markdown)
        let (rendered, anchors) = MarkdownReader.renderDocument(parsed)

        #expect(anchors.map(\.sourceLine) == [0, 2, 4])
        #expect(!rendered.string.contains("────"))
        let ruleAnchor = try #require(anchors.first { $0.sourceLine == 2 })
        let ruleStyle = try #require(rendered.attribute(.paragraphStyle, at: ruleAnchor.characterOffset, effectiveRange: nil) as? NSParagraphStyle)
        #expect(ruleStyle.textBlocks.count == 1)
    }

    @Test func computesWritingStatsForWordsCursorAndLineEndings() {
        let lf = WritingStats.compute(text: "# Hello world\nSecond line here", selectionLocation: 20)
        #expect(lf.words == 6)
        #expect(lf.readingMinutes == 1)
        #expect(lf.line == 2)
        #expect(lf.column == 7)
        #expect(lf.lineEnding == "LF")
        #expect(lf.formattedSummary.contains("6 words"))
        #expect(lf.formattedSummary.contains("Ln 2, Col 7"))
        #expect(lf.formattedSummary.contains("UTF-8 LF"))

        let crlf = WritingStats.compute(text: "One\r\nTwo", selectionLocation: 0)
        #expect(crlf.lineEnding == "CRLF")
        #expect(crlf.line == 1 && crlf.column == 1)
    }

    @Test func highlightsMarkdownSyntaxWithoutAffectingUndoStack() throws {
        _ = NSApplication.shared
        let doc = EditorDocument(untitledName: "Syntax")
        doc.textView.string = "# Heading\nUse `code` and **bold**."
        doc.undoManager.removeAllActions()

        MarkdownSyntaxHighlighter.highlight(doc.textView)
        #expect(!doc.undoManager.canUndo)

        let storage = try #require(doc.textView.textStorage)
        let ns = storage.string as NSString
        let hashColor = try #require(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(hashColor == .tertiaryLabelColor)

        let headingRange = ns.range(of: "Heading")
        let headingFont = try #require(storage.attribute(.font, at: headingRange.location, effectiveRange: nil) as? NSFont)
        #expect(headingFont.pointSize > MarkdownSyntaxHighlighter.baseFont.pointSize)

        let codeRange = ns.range(of: "code")
        let codeColor = try #require(storage.attribute(.foregroundColor, at: codeRange.location, effectiveRange: nil) as? NSColor)
        #expect(codeColor == .systemPink)
    }

    @Test func togglesSidebarVisibilityCleanly() {
        _ = NSApplication.shared
        let controller = EditorWindowController()
        defer { controller.window?.orderOut(nil) }

        #expect(controller.sidebarVisible)
        controller.toggleSidebar(nil)
        #expect(!controller.sidebarVisible)
        controller.toggleSidebar(nil)
        #expect(controller.sidebarVisible)
    }

    @Test func collapsesSingleBlankLinesBetweenStructuralBlocksInReader() {
        _ = NSApplication.shared
        let singleGap = "# Title\n\nParagraph"
        let doubleGap = "# Title\n\n\nParagraph"
        let singleRendered = MarkdownReader.render(singleGap).string
        let doubleRendered = MarkdownReader.render(doubleGap).string

        #expect(!singleRendered.contains("\n\n"))
        #expect(doubleRendered.contains("\n\n"))
    }
}
