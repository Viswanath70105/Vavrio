import AppKit

/// Keep the view and its scroller full width. Only the text container gets margins.
@MainActor
final class WritingTextView: NSTextView {
    private(set) var preferences = WritingPreferences()
    var usesWritingLayout: Bool { preferences.centered }

    private(set) var paragraphFocus = false
    private(set) var typewriterScrolling = false
    private var followScheduled = false
    private var viewportSize = NSSize.zero

    func setFocusOptions(paragraph: Bool, typewriter: Bool) {
        let wasFollowing = typewriterScrolling
        paragraphFocus = paragraph
        typewriterScrolling = typewriter
        needsDisplay = true
        if typewriter != wasFollowing {
            let origin = visibleRect.origin
            let previousInset = textContainerInset.height
            viewportSize = enclosingScrollView?.contentSize ?? .zero
            updateMargins()
            if !typewriter {
                scroll(NSPoint(x: 0, y: max(0, origin.y + textContainerInset.height - previousInset)))
            }
        }
        selectionMoved()
    }

    func viewportChanged() {
        guard typewriterScrolling, let size = enclosingScrollView?.contentSize, viewportSize != size else { return }
        viewportSize = size
        selectionMoved()
    }

    func selectionMoved() {
        if paragraphFocus { setNeedsDisplay(visibleRect) }
        guard typewriterScrolling, !followScheduled else { return }
        // Wait for AppKit to finish input, layout and native selection scrolling.
        followScheduled = true
        Task { [weak self] in
            guard let self else { return }
            followScheduled = false
            guard typewriterScrolling else { return }
            updateMargins()
            centerInsertionLine()
        }
    }

    private func centerInsertionLine() {
        guard selectedRange().length == 0, !hasMarkedText(), let layoutManager,
              let storage = textStorage, let clip = enclosingScrollView?.contentView,
              clip.bounds.height > 0 else { return }
        let caret = selectedRange().location
        guard caret <= storage.length else { return }
        let rect: NSRect
        if caret == storage.length, layoutManager.extraLineFragmentTextContainer != nil {
            rect = layoutManager.extraLineFragmentRect
        } else {
            guard storage.length > 0 else { return }
            let glyph = layoutManager.glyphIndexForCharacter(at: min(caret, storage.length - 1))
            rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let y = max(0, textContainerOrigin.y + rect.midY - clip.bounds.height / 2)
        if abs(y - clip.bounds.minY) > 0.5 { scroll(NSPoint(x: 0, y: y)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard paragraphFocus, !hasMarkedText(), selectedRanges.count == 1,
              let range = focusedBand() else { return }
        // Shade only the visible surface. Leave text attributes and selection colors intact.
        backgroundColor.withAlphaComponent(0.55).setFill()
        let area = dirtyRect.intersection(visibleRect)
        if area.minY < range.minY {
            NSRect(x: area.minX, y: area.minY, width: area.width, height: min(area.maxY, range.minY) - area.minY)
                .fill(using: .sourceOver)
        }
        if area.maxY > range.maxY {
            let start = max(area.minY, range.maxY)
            NSRect(x: area.minX, y: start, width: area.width, height: area.maxY - start).fill(using: .sourceOver)
        }
    }

    func focusedBand() -> NSRect? {
        guard let storage = textStorage, storage.length > 0, let layoutManager,
              NSMaxRange(selectedRange()) <= storage.length else { return nil }
        let paragraph = (storage.string as NSString).paragraphRange(for: selectedRange())
        let rect: NSRect
        if paragraph.length == 0 {
            rect = layoutManager.extraLineFragmentRect
        } else {
            let first = layoutManager.glyphIndexForCharacter(at: paragraph.location)
            let last = layoutManager.glyphIndexForCharacter(at: NSMaxRange(paragraph) - 1)
            rect = layoutManager.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
                .union(layoutManager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil))
        }
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateMargins()
    }

    func updateMargins() {
        let width = bounds.width
        let gutter = min(28, floor(width / 24))
        let margin = usesWritingLayout ? max(gutter, floor((width - CGFloat(preferences.width) - 10) / 2)) : gutter
        let vertical = typewriterScrolling ? max(30, floor(viewportSize.height / 2) - 10) : 30
        let inset = NSSize(width: margin, height: vertical)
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
        if let anchor { restoreTopCharacter(anchor) }
        selectionMoved()
    }

    func restoreTopCharacter(_ anchor: Int) {
        guard let layoutManager, let storage = textStorage, anchor < storage.length else { return }
        let glyph = layoutManager.glyphIndexForCharacter(at: anchor)
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        scroll(NSPoint(x: 0, y: anchor == 0 ? 0 : rect.minY + textContainerOrigin.y))
    }
}
