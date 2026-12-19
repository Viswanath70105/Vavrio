import AppKit
import Testing
@testable import Vavrio

@Suite(.serialized)
@MainActor
struct WritingPreferencesTests {
    @Test func defaultsPersistAcrossWindowsAndApplyToBackgroundTabs() throws {
        _ = NSApplication.shared
        let name = "VavrioTests." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let app = EditorWindowController(preferenceStore: store)
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let first = try #require(app.active)
        first.textView.insertText("A draft", replacementRange: NSRange(location: 0, length: 0))
        let selection = NSRange(location: 2, length: 5)
        first.textView.setSelectedRange(selection)
        let revision = first.session.revision
        app.newDocument(nil)
        let second = try #require(app.active)
        let value = WritingPreferences(family: "Georgia", size: 20, width: 560, spacing: 9)
        app.applyPreferences(value)
        #expect(!second.session.isDirty && !second.undoManager.canUndo)
        app.select(first)
        #expect(first.textView.selectedRange() == selection)
        #expect(first.session.revision == revision && first.session.text == "A draft")
        let storage = try #require(first.textView.textStorage)
        let font = try #require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == 20 && font.familyName == value.font().familyName)
        let style = try #require(storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.lineSpacing == 9)
        app.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(abs((first.textView.textContainer?.containerSize.width ?? 0) - 570) <= 1)
        app.toggleWritingLayout(nil)
        let next = EditorWindowController(preferenceStore: store)
        defer { next.window?.orderOut(nil) }
        next.newDocument(nil)
        #expect(next.preferences == app.preferences && !next.writingLayout)
        #expect(next.active?.textView.preferences == next.preferences)
        #expect(next.reader.textView.preferences == next.preferences)
    }

    @Test func sheetRespectsDefaultsAndReaderUsesTheChosenTypography() throws {
        _ = NSApplication.shared
        let p = WritingPreferences(size: 21, width: 600, spacing: 8)
        let sheet = WritingPreferencesSheet(p)
        let window = NSWindow(contentRect: sheet.frame, styleMask: .titled, backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = sheet
        sheet.layoutSubtreeIfNeeded()
        #expect(sheet.preferences == p)
        let grid = try #require(sheet.subviews.compactMap { $0 as? NSGridView }.first)
        for row in 1...3 {
            let slider = try #require(grid.cell(atColumnIndex: 1, rowIndex: row).contentView as? NSSlider)
            #expect(slider.frame.width > 100)
        }
        #expect(sheet.subviews.allSatisfy { sheet.bounds.contains($0.frame) })
        let parsed = MarkdownParser.parseDocument("Prose and `code`")
        let (result, _) = MarkdownReader.renderDocument(parsed, preferences: p)
        let font = try #require(result.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == 20)
        let code = (result.string as NSString).range(of: "code")
        let mono = try #require(result.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont)
        #expect(mono.isFixedPitch)
        let invalid = WritingPreferences(family: "Vavrio Nonexistent Font", size: -1, width: 2000, spacing: 100).bounded
        #expect(invalid.font().pointSize == 12 && invalid.width == 1000 && invalid.spacing == 14)
    }
}
