import AppKit
import Testing
@testable import Vavrio

@MainActor
@Suite(.serialized)
struct FocusTests {
    @Test func escapeRestoresWorkspaceWithoutChangingTheDocument() throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        let window = try #require(app.window)
        defer { window.orderOut(nil) }
        app.newDocument(nil)
        let doc = try #require(app.active)
        let view = doc.textView
        view.string = "# Header\n\nSome text."
        view.didChangeText()
        view.setSelectedRange(NSRange(location: 10, length: 4))
        app.setViewMode(.split)
        window.contentView?.layoutSubtreeIfNeeded()
        let toolbar = window.toolbar?.isVisible
        let width = doc.scrollView.frame.width
        let revision = doc.session.revision
        app.toggleDistractionFree(nil)
        #expect(app.distractionFree && app.viewMode == .source)
        #expect(!app.sidebarVisible && !app.tabsVisible && !app.statusVisible)
        #expect(window.toolbar?.isVisible == false)
        #expect(doc.scrollView.frame.width > width)
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!app.distractionFree && app.viewMode == .split)
        #expect(app.sidebarVisible && app.tabsVisible && app.statusVisible)
        #expect(window.toolbar?.isVisible == toolbar)
        #expect(abs(doc.scrollView.frame.width - width) <= 1)
        #expect(view.selectedRange() == NSRange(location: 10, length: 4))
        #expect(doc.session.revision == revision && doc.session.text == view.string)

        app.toggleSidebar(nil)
        app.toggleDistractionFree(nil)
        app.toggleDistractionFree(nil)
        #expect(!app.sidebarVisible)
    }

    @Test func failedReadRevealsStatusAndClosingLastTabRestoresWorkspace() async throws {
        _ = NSApplication.shared
        let app = EditorWindowController(read: { _ in throw CocoaError(.fileReadUnknown) },
                                         presentAlert: { _, _ in })
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let first = try #require(app.active)
        app.toggleDistractionFree(nil)
        #expect(!app.statusVisible)
        app.openURL(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md"))
        #expect(app.busy && app.statusVisible)
        let deadline = ContinuousClock.now + .seconds(5)
        while app.busy && ContinuousClock.now < deadline { await Task.yield() }
        #expect(app.active === first && app.statusVisible)
        app.closeDocument(nil)
        while app.transitioning && ContinuousClock.now < deadline { await Task.yield() }
        #expect(app.active == nil && !app.distractionFree && app.tabsVisible && app.sidebarVisible)
    }

    @Test func focusBandFollowsWrappedParagraphsAndSelection() throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let doc = try #require(app.active)
        let view = doc.textView
        app.window?.contentView?.layoutSubtreeIfNeeded()
        let middle = String(repeating: "long paragraph ", count: 45)
        let source = "First\r\n" + middle + "\r\nLast"
        view.string = source
        view.didChangeText()
        let selected = (source as NSString).range(of: middle)
        view.setSelectedRange(NSRange(location: selected.location, length: 0))
        app.toggleParagraphFocus(nil)
        #expect(view.paragraphFocus && !view.typewriterScrolling)
        let band = try #require(view.focusedBand())
        #expect(band.height > 50)
        view.setSelectedRange(NSRange(location: NSMaxRange(selected) - 1, length: 0))
        #expect(view.focusedBand() == band)
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        let end = try #require(view.focusedBand())
        #expect(end.minY >= band.maxY)
        app.toggleParagraphFocus(nil)
        #expect(!view.paragraphFocus && doc.session.text == source)
    }

    @Test func typewriterCentersInsertionLinesAndRestoresMargins() async throws {
        _ = NSApplication.shared
        let app = EditorWindowController()
        defer { app.window?.orderOut(nil) }
        app.newDocument(nil)
        let doc = try #require(app.active)
        let view = doc.textView
        app.window?.contentView?.layoutSubtreeIfNeeded()
        let text = String(repeating: "A short line\n", count: 60)
        view.string = text
        view.didChangeText()
        app.toggleTypewriter(nil)
        for position in [0, 260, text.utf16.count - 2, text.utf16.count] {
            view.setSelectedRange(NSRange(location: position, length: 0))
            await Task.yield()
            try await Task.sleep(for: .milliseconds(25))
            let band = try #require(view.focusedBand())
            #expect(abs(band.midY - view.visibleRect.midY) < 5, "Caret at \(position), band \(band), visible \(view.visibleRect)")
        }
        app.toggleTypewriter(nil)
        #expect(view.textContainerInset.height == 30)
        #expect(doc.session.text == text)
        #expect(!view.typewriterScrolling && !view.paragraphFocus)
    }
}
