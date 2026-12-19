import AppKit
import Testing
@testable import Vavrio

struct MarkdownEditTests {
    private func apply(_ action: MarkdownEdit.Action, to text: String, selection: NSRange? = nil) -> String? {
        let caret = selection ?? NSRange(location: text.utf16.count, length: 0)
        guard let edit = MarkdownEdit.make(action, text: text, selection: caret) else { return nil }
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    @Test func continuesListsAndQuotesUsingLocalTerminators() {
        for (text, expected) in [
            ("- one", "- one\n- "), ("  + [X] done", "  + [X] done\n  + [ ] "),
            ("* [ ] ", ""), ("- ", ""), ("  009) hello", "  009) hello\n  010) "),
            ("foo\r\n1. 🐦", "foo\r\n1. 🐦\r\n2. "), ("foo\r- two", "foo\r- two\r- "),
            ("> quote", "> quote\n> "), ("> > ", "> "), ("> - ", "> "),
            ("> 1. apple", "> 1. apple\n> 2. ")
        ] {
            #expect(apply(.newLine, to: text) == expected)
        }
        #expect(apply(.newLine, to: "- abc\r\nnext", selection: NSRange(location: 3, length: 0)) == "- a\r\n- bc\r\nnext")
        #expect(apply(.newLine, to: "ordinary") == nil)
        #expect(apply(.newLine, to: "- item", selection: NSRange(location: 1, length: 3)) == nil)
    }

    @Test func leavesFencedCodeAloneEvenBeforeHighlighting() {
        for text in ["```swift\n- code", "  ~~~~\r\n~~~\r\n2. x", "abc\r```\r- test"] {
            #expect(apply(.newLine, to: text) == nil)
            #expect(apply(.indent, to: text) == nil)
            #expect(apply(.wrap("**"), to: text) == nil)
        }
        let text = "```\n- code\n```\n- item"
        #expect(apply(.newLine, to: text) == text + "\n- ")
    }

    @Test func indentationPreservesSelectedLineBoundaries() {
        let text = "- a\r\n- b\nlast"
        let selected = NSRange(location: 0, length: 9)
        let indented = "  - a\r\n  - b\nlast"
        #expect(apply(.indent, to: text, selection: selected) == indented)
        #expect(apply(.outdent, to: indented, selection: NSRange(location: 0, length: 13)) == text)
        #expect(apply(.outdent, to: "\t- x") == "- x")
        #expect(apply(.indent, to: "plain") == nil)
    }

    @Test func togglesWrappersAndSelectsTheEditableLinkPart() throws {
        let label = "🌊 café"
        let selected = NSRange(location: 0, length: label.utf16.count)
        for mark in ["**", "*", "`", "~~"] {
            let wrap = try #require(MarkdownEdit.make(.wrap(mark), text: label, selection: selected))
            #expect(wrap.replacement == mark + label + mark)
            #expect(apply(.wrap(mark), to: wrap.replacement, selection: wrap.selection) == label)
        }
        let link = try #require(MarkdownEdit.make(.link, text: label, selection: selected))
        #expect(link.replacement == "[🌊 café](https://)")
        #expect((link.replacement as NSString).substring(with: link.selection) == "https://")
        let url = "https://example.com/notes"
        let address = try #require(MarkdownEdit.make(.link, text: url, selection: NSRange(location: 0, length: url.utf16.count)))
        #expect(address.replacement == "[Link](https://example.com/notes)")
        #expect((address.replacement as NSString).substring(with: address.selection) == "Link")
    }

    @MainActor @Test func nativeCommandsUpdateSessionAndUndoInOneStep() throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let doc = try #require(app.active)
        let view = doc.textView
        view.string = "- apple"
        view.didChangeText()
        view.setSelectedRange(NSRange(location: 2, length: 5))
        doc.undoManager.beginUndoGrouping()
        app.toggleBold(nil)
        doc.undoManager.endUndoGrouping()
        #expect(doc.session.text == "- **apple**")
        #expect(view.selectedRange() == NSRange(location: 4, length: 5))
        app.undoDocument(nil)
        #expect(doc.session.text == "- apple")
        app.redoDocument(nil)
        #expect(doc.session.text == "- **apple**")
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(doc.session.text == "- **apple**\n- ")
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(doc.session.text == "- **apple**\n  - ")
        app.setViewMode(.reader)
        app.toggleItalic(nil)
        #expect(doc.session.text == "- **apple**\n  - ")
        #expect(app.commandItems().first { $0.title == "Toggle Bold" }?.enabled == false)
    }
}
