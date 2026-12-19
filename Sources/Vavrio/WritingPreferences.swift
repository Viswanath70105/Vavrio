import AppKit

/// Stored only in Vavrio's defaults domain. Never embedded in Markdown.
struct WritingPreferences: Equatable, Codable {
    private static let key = "writing.preferences.v1"
    var family = ""
    var size = 16
    var width = 680
    var spacing = 5
    var centered = true

    var bounded: Self {
        var value = self
        value.size = min(28, max(12, size))
        value.width = min(1000, max(440, width))
        value.spacing = min(14, max(0, spacing))
        return value
    }

    static func load(from defaults: UserDefaults?) -> Self {
        guard let data = defaults?.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved.bounded
    }

    func save(to defaults: UserDefaults?) {
        defaults?.set(try? JSONEncoder().encode(bounded), forKey: Self.key)
    }

    @MainActor func font(offset: CGFloat = 0, weight: NSFont.Weight = .regular) -> NSFont {
        let points = CGFloat(size) + offset
        if !family.isEmpty, let font = NSFontManager.shared.font(
            withFamily: family, traits: [], weight: weight == .regular ? 5 : 9, size: points
        ) { return font }
        return .systemFont(ofSize: points, weight: weight)
    }

    @MainActor var codeFont: NSFont {
        .monospacedSystemFont(ofSize: max(11, CGFloat(size) - 2), weight: .regular)
    }
}

@MainActor
final class WritingPreferencesSheet: NSView {
    private let family = NSPopUpButton()
    private let size = NSSlider()
    private let width = NSSlider()
    private let spacing = NSSlider()
    private let layout = NSButton(checkboxWithTitle: "Use centered Writing Layout", target: nil, action: nil)
    private let values = (0..<3).map { _ in NSTextField(labelWithString: "") }
    private let sample = NSTextField(wrappingLabelWithString: "")

    var preferences: WritingPreferences {
        WritingPreferences(family: family.indexOfSelectedItem > 0 ? family.titleOfSelectedItem ?? "" : "",
                           size: size.integerValue, width: width.integerValue, spacing: spacing.integerValue,
                           centered: layout.state == .on)
    }

    init(_ initial: WritingPreferences) {
        super.init(frame: NSRect(x: 0, y: 0, width: 370, height: 296))
        family.addItem(withTitle: "System")
        family.addItems(withTitles: NSFontManager.shared.availableFontFamilies.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
        family.setAccessibilityLabel("Prose font")
        family.target = self
        family.action = #selector(refresh)
        layout.target = self
        layout.action = #selector(refresh)
        let reset = NSButton(title: "Restore Defaults", target: self, action: #selector(restore))
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Prose font"), family, NSGridCell.emptyContentView],
            [NSTextField(labelWithString: "Text size"), size, values[0]],
            [NSTextField(labelWithString: "Column width"), width, values[1]],
            [NSTextField(labelWithString: "Line spacing"), spacing, values[2]]
        ])
        grid.row(at: 0).mergeCells(in: NSRange(location: 1, length: 2))
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10
        grid.yPlacement = .center
        for (i, row) in [(size, 12, 28, "Text size"), (width, 440, 1000, "Column width"),
                         (spacing, 0, 14, "Line spacing")].enumerated() {
            let (slider, low, high, label) = row
            slider.minValue = Double(low)
            slider.maxValue = Double(high)
            slider.setAccessibilityLabel(label)
            slider.target = self
            slider.action = #selector(refresh)
            values[i].font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            values[i].alignment = .right
            values[i].widthAnchor.constraint(equalToConstant: 54).isActive = true
        }
        sample.maximumNumberOfLines = 2
        sample.lineBreakMode = .byTruncatingTail
        for view in [grid, sample, layout, reset] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            layout.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 14),
            layout.leadingAnchor.constraint(equalTo: leadingAnchor),
            sample.topAnchor.constraint(equalTo: layout.bottomAnchor, constant: 16),
            sample.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            sample.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            sample.heightAnchor.constraint(equalToConstant: 86),
            reset.leadingAnchor.constraint(equalTo: leadingAnchor),
            reset.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        populate(initial)
    }

    required init?(coder: NSCoder) { fatalError("Use init(_:)") }

    private func populate(_ value: WritingPreferences) {
        family.selectItem(at: max(0, family.indexOfItem(withTitle: value.family)))
        size.integerValue = value.size
        width.integerValue = value.width
        spacing.integerValue = value.spacing
        layout.state = value.centered ? .on : .off
        refresh()
    }

    @objc private func restore() { populate(WritingPreferences()) }

    @objc private func refresh() {
        let p = preferences
        for (field, value) in zip(values, [p.size, p.width, p.spacing]) { field.stringValue = "\(value) pt" }
        width.isEnabled = p.centered
        let style = NSMutableParagraphStyle()
        style.lineSpacing = CGFloat(p.spacing)
        sample.attributedStringValue = NSAttributedString(
            string: "The first ferry crosses the bay.\nMorning light fills the harbor.",
            attributes: [.font: p.centered ? p.font() : p.codeFont, .paragraphStyle: style,
                         .foregroundColor: NSColor.labelColor])
    }
}
