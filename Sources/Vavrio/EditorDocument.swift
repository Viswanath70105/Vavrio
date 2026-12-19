import AppKit

/// Keeping a native editor per open document preserves selection, scrolling and undo.
@MainActor
final class EditorDocument: NSObject, NSTextStorageDelegate {
    let id = UUID()
    var foldedHeadings = Set<String>()
    private var openingURL: URL?
    let session: DocumentSession
    var url: URL? { session.file?.url ?? openingURL }
    var displayName: String {
        if let url { return url.lastPathComponent }
        if case .untitled(let name) = session.origin { return name }
        return "Opening…"
    }
    func finishOpening() { openingURL = nil }
    let undoManager = UndoManager()
    let scrollView = NSScrollView()
    let textView: WritingTextView
    private var highlightTask: Task<Void, Never>?

    // One observed character edit can be restyled locally in fence-free documents.
    // Coalesced edits, composition and incomplete passes require a fresh scan.
    private var allowsLocalHighlight = false
    private var changedRange: NSRange?

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        // This storage belongs to the native editor and is only mutated on the main actor.
        MainActor.assumeIsolated {
            if changedRange != nil { allowsLocalHighlight = false }
            changedRange = editedRange
        }
    }

    func apply(_ preferences: WritingPreferences) {
        textView.apply(preferences) { scheduleHighlight(immediate: true) }
    }

    func scheduleHighlight(immediate: Bool = false) {
        highlightTask?.cancel()
        let edit = changedRange
        changedRange = nil
        let local = allowsLocalHighlight && !immediate
        allowsLocalHighlight = false
        guard !textView.hasMarkedText(), let storage = textView.textStorage else { return }

        if local, let edit, NSMaxRange(edit) <= storage.length,
           storage.length <= MarkdownSyntaxHighlighter.highlightCharacterLimit {
            // Include both sides of a possible newline insertion or deletion.
            let start = max(0, edit.location - 1)
            let end = min(storage.length, NSMaxRange(edit) + 1)
            let text = storage.string as NSString
            let lines = text.lineRange(for: NSRange(location: start, length: end - start))
            if lines.length < 4_096 {
                let slice = text.substring(with: lines)
                if !slice.contains("```") && !slice.contains("~~~") {
                    allowsLocalHighlight = MarkdownSyntaxHighlighter.highlight(textView, lines: lines)
                    return
                }
            }
        }
        if immediate || storage.length < 4_096 {
            allowsLocalHighlight = MarkdownSyntaxHighlighter.highlight(textView, resetBase: immediate)
            return
        }
        highlightTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self, !Task.isCancelled, !textView.hasMarkedText() else { return }
            allowsLocalHighlight = MarkdownSyntaxHighlighter.highlight(textView)
        }
    }

    init(url: URL? = nil, untitledName: String? = nil) {
        openingURL = url
        session = DocumentSession(untitledName: untitledName)
        textView = WritingTextView(frame: .zero)
        super.init()
        textView.textStorage?.delegate = self
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = MarkdownSyntaxHighlighter.baseFont
        textView.typingAttributes = MarkdownSyntaxHighlighter.baseTypingAttributes
        textView.updateMargins()
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
    }
}
