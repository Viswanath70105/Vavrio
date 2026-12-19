import AppKit
import Testing
@testable import Vavrio

@MainActor
@Suite(.serialized)
struct WritingLayoutTests {
    @Test func indexTracksUTF16SelectionsAndMixedLineEndings() {
        let index = WritingStats.Index("a😀\r\nb\rc\n")
        #expect(index.stats(at: -1).column == 1)
        #expect(index.stats(at: 3).column == 4)
        #expect(index.stats(at: 5).line == 2)
        #expect(index.stats(at: 5).column == 1)
        #expect(index.start(ofLine: 2) == 7)
        let end = index.stats(at: 999)
        #expect(end.words == 3 && end.characters == 7)
        #expect(end.lineEnding == "CRLF")
        #expect(end.line == 4 && end.column == 1)
        #expect(WritingStats.Index("").stats(at: 0).readingMinutes == 0)
    }

    @Test func layoutAdaptsWithoutEditingOrLosingHistory() throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let doc = try #require(app.active)
        let view = doc.textView
        let window = try #require(app.window)
        window.setContentSize(NSSize(width: 1300, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        let container = try #require(view.textContainer)
        #expect(abs(container.containerSize.width - 690) <= 1)
        #expect(view.textContainerInset.width > 50)
        app.toggleWritingLayout(nil)
        #expect(container.containerSize.width > 700)
        #expect(!app.reader.textView.usesWritingLayout)
        #expect(!doc.session.isDirty && !doc.undoManager.canUndo)
        let text = "# Café\r\nA **bold** word, 🌊 and `code`.\r\n- A list item\r\n"
        doc.undoManager.beginUndoGrouping()
        view.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        doc.undoManager.endUndoGrouping()
        view.breakUndoCoalescing()
        let storage = try #require(view.textStorage)
        func font(_ string: String) throws -> NSFont {
            let location = (storage.string as NSString).range(of: string).location
            return try #require(storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
        }
        #expect(try font("word").isFixedPitch)
        let selection = (text as NSString).range(of: "🌊")
        view.setSelectedRange(selection)
        let revision = doc.session.revision
        app.toggleWritingLayout(nil)
        #expect(view.selectedRange() == selection)
        #expect(doc.session.revision == revision)
        #expect(view.string.utf8.elementsEqual(text.utf8))
        #expect(doc.session.text.utf8.elementsEqual(text.utf8))
        #expect(try !font("word").isFixedPitch)
        #expect(try font("code").isFixedPitch)
        let traits = NSFontManager.shared.traits(of: try font("bold"))
        #expect(traits.contains(.boldFontMask) && !traits.contains(.italicFontMask))
        let item = (text as NSString).range(of: "list").location
        let style = try #require(storage.attribute(.paragraphStyle, at: item, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.headIndent > 0)

        app.setViewMode(.split)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(view.textContainerInset.width < 28)
        #expect(container.containerSize.width > 200)
        app.setViewMode(.source)
        app.undoDocument(nil)
        #expect(view.string.isEmpty && !doc.session.isDirty)
        app.redoDocument(nil)
        #expect(doc.session.text.utf8.elementsEqual(text.utf8))
    }

    @Test func switchingLayoutKeepsTheVisiblePassageAndCleanFile() async throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let text = (1...80).map { "Paragraph \($0). " + String(repeating: "A walk along the shore. ", count: 6) }
            .joined(separator: "\r\n")
        let bytes = Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let app = EditorWindowController()
        defer { app.window?.orderOut(nil) }
        app.openURL(url)
        while app.busy { await Task.yield() }
        let doc = try #require(app.active)
        let view = doc.textView
        let layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        app.window?.setContentSize(NSSize(width: 1280, height: 600))
        app.window?.contentView?.layoutSubtreeIfNeeded()
        layout.ensureLayout(for: container)
        let target = (text as NSString).range(of: "Paragraph 30.")
        view.setSelectedRange(target)
        let glyph = layout.glyphIndexForCharacter(at: target.location)
        let y = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + view.textContainerOrigin.y
        view.scroll(NSPoint(x: 0, y: y))
        let index = WritingStats.Index(text)
        #expect(index.lineIndex(at: view.topVisibleCharacter()) == 29)
        for _ in 0..<2 {
            app.toggleWritingLayout(nil)
            #expect(index.lineIndex(at: view.topVisibleCharacter()) == 29)
            #expect(view.selectedRange() == target)
            #expect(!doc.session.isDirty && !doc.undoManager.canUndo)
            #expect(view.string.utf8.elementsEqual(text.utf8))
        }
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func localStylingMatchesFreshPassAcrossLineAndFenceEdits() throws {
        _ = NSApplication.shared
        let doc = EditorDocument(untitledName: "Draft")
        let view = doc.textView
        view.string = "# Title\n- first\n*second*\nlast\n"
        doc.scheduleHighlight(immediate: true)
        let reference = EditorDocument(untitledName: "Reference")
        for (before, after) in [("first", "**one**"), ("\n*second", " *second"), ("last", "## last\n- next"),
                                ("- next", "```swift\nlet x = 1\n```\n- next"), ("```swift", "plain"), ("```", "")] {
            let range = (view.string as NSString).range(of: before)
            try #require(range.location != NSNotFound)
            view.replaceCharacters(in: range, with: after)
            doc.scheduleHighlight()
            reference.textView.string = view.string
            reference.scheduleHighlight(immediate: true)
            let expected = try #require(reference.textView.textStorage)
            #expect(view.textStorage?.isEqual(to: expected) == true, "After replacing \(before)")
        }
    }

    @Test func latestStatsAndHighlightSurviveRapidChangesAndTabSwitches() async throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let first = try #require(app.active)
        first.textView.string = String(repeating: "older words\n", count: 1200)
        first.textView.didChangeText()
        app.newDocument(nil)
        let second = try #require(app.active)
        second.textView.string = "# Updated\n" + String(repeating: "word\n", count: 2000)
        second.textView.didChangeText()
        second.textView.setSelectedRange(NSRange(location: 10, length: 0))
        let deadline = ContinuousClock.now + .seconds(4)
        while app.writingStats?.words != 2002 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(app.writingStats?.words == 2002)
        #expect(app.writingStats?.line == 2 && app.writingStats?.column == 1)
        second.textView.setSelectedRange(NSRange(location: 15, length: 0))
        #expect(app.writingStats?.line == 3)
        let font = try #require(second.textView.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize > MarkdownSyntaxHighlighter.baseFont.pointSize)
        app.toggleWritingLayout(nil)
        app.select(first)
        #expect(!first.textView.usesWritingLayout)
        #expect(app.writingStats?.words != 2002)
    }
}
