import AppKit
import Testing
@testable import Vavrio

@Suite(.serialized)
struct OutlineTests {
    @Test func hierarchyAndProse() throws {
        let source = "# One\r\nHi [there](https://example.org) `ignored`.\r\n### Two\r\n```\n# Hidden\n```\n###### Deep\n# One"
        let result = DocumentOutline(source)
        #expect(result.headings.map(\.line) == [0, 2, 6, 7])
        #expect(result.headings.map(\.words) == [5, 2, 1, 1])
        #expect(result.words == 6)
        #expect(result.characters == source.count)
        #expect(result.current(5) == 1)
        #expect(result.current(7) == 3)
        let folded = Set([try #require(result.headings.first).key])
        #expect(result.rows(query: "", folded: folded) == [0, 3])
        #expect(result.rows(query: "deep", folded: folded) == [2])
    }

    @MainActor @Test func unsavedOutlineNavigationAndSelection() async throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        let window = try #require(app.window)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 1300, height: 670))
        window.contentView?.layoutSubtreeIfNeeded()
        app.newDocument(nil)
        let doc = try #require(app.active)
        let view = doc.textView
        let prefix = "# First\n👋 hello\n"
        view.string = prefix + "## Second"
        view.didChangeText()
        view.setSelectedRange(NSRange(location: 2, length: 0))
        app.goToHeading(nil)
        let panel = app.outlinePanel
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(!panel.view.isHidden)
        #expect((200...420).contains(panel.view.frame.width))
        for _ in 0..<100 where panel.model == nil { try await Task.sleep(for: .milliseconds(30)) }
        #expect(panel.table.numberOfRows == 2)
        let split = try #require(panel.view.superview as? NSSplitView)
        split.setPosition(split.bounds.width - 340, ofDividerAt: 1)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(panel.view.frame.width - 340) < 3)
        let row = try #require(panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSStackView)
        let fold = try #require(row.arrangedSubviews.first as? NSButton)
        fold.performClick(nil)
        #expect(panel.table.numberOfRows == 1)
        panel.search.stringValue = "Second"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(panel.table.numberOfRows == 1)
        panel.jump?(2)
        #expect(view.selectedRange().location == prefix.utf16.count)
        app.navigateBack(nil)
        #expect(view.selectedRange().location == 2)
        app.navigateForward(nil)
        #expect(view.selectedRange().location == prefix.utf16.count)
        app.newDocument(nil)
        let other = app.active
        app.navigateBack(nil)
        #expect(app.active === doc)
        app.navigateForward(nil)
        #expect(app.active === other)
        app.navigateBack(nil)
        panel.mode.selectedSegment = 1
        panel.changeMode()
        view.setSelectedRange(NSRange(location: 2, length: 5))
        for _ in 0..<100 where panel.selection.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
        #expect(panel.selection.contains("5 characters"))
        app.toggleDistractionFree(nil)
        #expect(panel.view.isHidden)
        app.toggleDistractionFree(nil)
        #expect(!panel.view.isHidden)
        for mode in [EditorWindowController.ViewMode.split, .reader] {
            app.setViewMode(mode)
            app.jump(to: 0)
            #expect(view.selectedRange().location == 0)
            app.jump(to: 2)
            #expect(view.selectedRange().location == prefix.utf16.count)
        }
    }

    @MainActor @Test func jumpBeforeReaderFinishesRendering() async throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        let window = try #require(app.window)
        defer { window.orderOut(nil) }
        app.newDocument(nil)
        let doc = try #require(app.active)
        doc.textView.string = (0..<80).map { "# Section " + String($0) }.joined(separator: "\n")
        doc.textView.didChangeText()
        app.toggleOutline(nil)
        doc.textView.insertText("# Latest\n", replacementRange: NSRange(location: 0, length: 0))
        app.setViewMode(.reader)
        window.contentView?.layoutSubtreeIfNeeded()
        app.jump(to: 60)
        for _ in 0..<100 where app.reader.scrollFraction() == 0 || app.outlinePanel.model == nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(app.reader.scrollFraction() > 0.5)
        #expect(app.outlinePanel.model?.headings.first?.title == "Latest")
        #expect(app.outlinePanel.model?.headings.count == 81)
    }
}
