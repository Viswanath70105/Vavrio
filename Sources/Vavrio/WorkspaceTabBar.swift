import AppKit

/// A single unified workspace tab containing its title, dirty indicator, and close button.
@MainActor
final class WorkspaceTabItemView: NSView {
    let selectButton = NSButton()
    let closeButton = NSButton()
    private let dirtyDot = NSView()
    private let accentLine = NSView()
    private lazy var titleInset = selectButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private(set) var isActiveTab = false

    init(index: Int, target: AnyObject, selectAction: Selector, closeAction: Selector) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6

        dirtyDot.wantsLayer = true
        dirtyDot.layer?.cornerRadius = 3
        dirtyDot.isHidden = true

        selectButton.isBordered = false
        selectButton.font = .systemFont(ofSize: 12.5, weight: .regular)
        selectButton.lineBreakMode = .byTruncatingMiddle
        selectButton.alignment = .left
        selectButton.target = target
        selectButton.action = selectAction
        selectButton.tag = index

        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")
        closeButton.symbolConfiguration = .init(pointSize: 9.5, weight: .semibold)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = target
        closeButton.action = closeAction
        closeButton.tag = index

        accentLine.wantsLayer = true
        accentLine.layer?.cornerRadius = 1
        accentLine.isHidden = true

        for view in [dirtyDot, selectButton, closeButton, accentLine] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            dirtyDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            dirtyDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dirtyDot.widthAnchor.constraint(equalToConstant: 6),
            dirtyDot.heightAnchor.constraint(equalToConstant: 6),
            titleInset,
            selectButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            selectButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
            accentLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            accentLine.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            accentLine.bottomAnchor.constraint(equalTo: bottomAnchor),
            accentLine.heightAnchor.constraint(equalToConstant: 2)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not implemented") }

    func configure(title: String, toolTip: String, isActive: Bool, isDirty: Bool,
                   canSelect: Bool, canClose: Bool) {
        isActiveTab = isActive
        dirtyDot.isHidden = !isDirty
        titleInset.constant = isDirty ? 20 : 10
        selectButton.title = title
        selectButton.setAccessibilityLabel(isDirty ? title + ", unsaved changes" : title)
        selectButton.font = .systemFont(ofSize: 12.5, weight: isActive ? .medium : .regular)
        selectButton.contentTintColor = isActive ? .labelColor : .secondaryLabelColor
        selectButton.toolTip = toolTip
        selectButton.isEnabled = canSelect
        closeButton.toolTip = "Close " + title
        closeButton.setAccessibilityLabel("Close " + title)
        closeButton.isEnabled = canClose
        accentLine.isHidden = !isActive
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dirtyDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            accentLine.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            let opacity: CGFloat = isActiveTab ? 0.11 : (isHovered ? 0.06 : 0)
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(opacity).cgColor
        }
        closeButton.alphaValue = (isActiveTab || isHovered) ? 1.0 : 0.45
    }
}

/// Editor-scoped tab bar sitting cleanly above the editor/reader pane.
@MainActor
final class WorkspaceTabBar: NSView {
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    let addButton = NSButton()
    private let bottomSeparator = NSBox()
    private(set) var tabViews: [WorkspaceTabItemView] = []

    init(target: AnyObject, addAction: Selector) {
        super.init(frame: .zero)
        wantsLayer = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.documentView = stack
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        addButton.isBordered = false
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Markdown Document")
        addButton.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        addButton.contentTintColor = .secondaryLabelColor
        addButton.toolTip = "New Markdown Document (⌘N)"
        addButton.target = target
        addButton.action = addAction
        addButton.translatesAutoresizingMaskIntoConstraints = false

        bottomSeparator.boxType = .separator
        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        addSubview(addButton)
        addSubview(bottomSeparator)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),
            scrollView.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            stack.heightAnchor.constraint(equalToConstant: 33),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 24),
            addButton.heightAnchor.constraint(equalToConstant: 24),
            bottomSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not implemented") }

    func rebuild(count: Int, target: AnyObject, selectAction: Selector, closeAction: Selector) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        tabViews = (0..<count).map { index in
            let tab = WorkspaceTabItemView(index: index, target: target, selectAction: selectAction, closeAction: closeAction)
            stack.addArrangedSubview(tab)
            return tab
        }
    }
}
