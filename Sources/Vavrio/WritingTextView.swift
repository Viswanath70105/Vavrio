import AppKit

/// Keep the view and its scroller full width. Only the text container gets margins.
@MainActor
final class WritingTextView: NSTextView {
    private(set) var preferences = WritingPreferences()
    var usesWritingLayout: Bool { preferences.centered }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateMargins()
    }

    func updateMargins() {
        let width = bounds.width
        let gutter = min(28, floor(width / 24))
        let margin = usesWritingLayout ? max(gutter, floor((width - CGFloat(preferences.width) - 10) / 2)) : gutter
        let inset = NSSize(width: margin, height: 30)
        if textContainerInset != inset { textContainerInset = inset }
    }

    func topVisibleCharacter() -> Int {
        guard let layoutManager, let textContainer, let length = textStorage?.length, length > 0 else { return 0 }
        let y = max(0, visibleRect.minY - textContainerOrigin.y)
        let point = NSPoint(x: textContainer.lineFragmentPadding, y: y)
        let index = layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        return min(index, length - 1)
    }

    func apply(_ value: WritingPreferences, restyle: () -> Void = {}) {
        guard value != preferences else { return }
        let anchor = visibleRect.minY > 0 ? topVisibleCharacter() : nil
        preferences = value
        updateMargins()
        restyle()
        // Keep the same passage at the top when paragraphs rewrap.
        if let anchor, let layoutManager, let textContainer, let storage = textStorage, anchor < storage.length {
            layoutManager.ensureLayout(for: textContainer)
            let glyph = layoutManager.glyphIndexForCharacter(at: anchor)
            let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            scroll(NSPoint(x: 0, y: rect.minY + textContainerOrigin.y))
        }
    }
}
