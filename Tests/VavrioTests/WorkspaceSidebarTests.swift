import AppKit
import Testing
@testable import Vavrio

@MainActor
struct WorkspaceSidebarTests {
    @Test func nestedNamesFitTheResizableSidebarAndOpenTheSelectedFile() async throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        let window = try #require(app.window)
        defer { window.orderOut(nil) }
        let root = try #require(window.contentView)
        let split = try #require(root.subviews.compactMap { $0 as? NSSplitView }.first)
        let sidebar = try #require(split.arrangedSubviews.first)
        let scroll = try #require(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let outline = try #require(scroll.documentView as? NSOutlineView)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = folder.appendingPathComponent("Projects/scene_number_006")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = nested.appendingPathComponent("CHAPTER_NOTES.md")
        let longFile = nested.appendingPathComponent(String(repeating: "very-long-", count: 8) + "name.markdown")
        try Data("# Notes".utf8).write(to: file)
        try Data("# Long".utf8).write(to: longFile)
        window.setContentSize(NSSize(width: 1440, height: 660))
        root.layoutSubtreeIfNeeded()
        app.openWorkspace(folder)
        for row in 0...2 {
            let deadline = ContinuousClock.now + .seconds(4)
            while outline.numberOfRows <= row && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(outline.numberOfRows > row)
            if row < 2 { outline.expandItem(outline.item(atRow: row)) }
        }
        root.layoutSubtreeIfNeeded()
        #expect(sidebar.frame.width == 270)
        #expect(outline.numberOfRows == 4)
        for row in [1, 2] {
            let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
            let label = try #require(cell.textField)
            #expect(label.bounds.width >= label.intrinsicContentSize.width)
        }

        for width: CGFloat in [200, 520, 310] {
            split.setPosition(width, ofDividerAt: 0)
            root.layoutSubtreeIfNeeded()
            #expect(abs(sidebar.frame.width - width) <= 1)
            #expect(abs(outline.frame.width - scroll.contentSize.width) <= 1)
            let cell = try #require(outline.view(atColumn: 0, row: 3, makeIfNecessary: true) as? NSTableCellView)
            let label = try #require(cell.textField)
            #expect(label.convert(label.bounds, to: outline).maxX <= outline.visibleRect.maxX)
            #expect(label.lineBreakMode == .byTruncatingMiddle)
            let node = try #require(outline.item(atRow: 3) as? MarkdownBrowser.Node)
            #expect(node.entry.url.lastPathComponent == longFile.lastPathComponent)
            #expect(cell.toolTip == node.entry.url.path)
        }
        app.toggleSidebar(nil)
        root.layoutSubtreeIfNeeded()
        app.toggleSidebar(nil)
        root.layoutSubtreeIfNeeded()
        #expect(sidebar.frame.width == 310)
        window.setContentSize(NSSize(width: 980, height: 600))
        root.layoutSubtreeIfNeeded()
        #expect(sidebar.frame.width == 310)
        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        let deadline = ContinuousClock.now + .seconds(4)
        while app.busy && ContinuousClock.now < deadline { await Task.yield() }
        #expect(app.active?.session.text == "# Notes")
        #expect(app.documents.count == 1)
    }
}
