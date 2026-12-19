import AppKit

@MainActor
final class OutlinePanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 400))
    let search = NSSearchField()
    let mode = NSSegmentedControl(labels: ["Outline", "Statistics"], trackingMode: .selectOne, target: nil, action: nil)
    let table = NSTableView()
    private let scroll = NSScrollView()
    private let stats = NSScrollView()
    private let report = NSTextView()
    private let section = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "")
    private var rows = [Int]()
    private var positions = [Int: Int]()
    private var current: Int?
    private(set) var model: DocumentOutline?
    private weak var document: EditorDocument?
    var jump: ((Int) -> Void)?
    var selectionChanged: (() -> Void)?
    var selection: String = "" { didSet { displayReport() } }
    var showsStats: Bool { mode.selectedSegment == 1 }

    override init() {
        super.init()
        view.isHidden = true
        mode.target = self
        mode.action = #selector(changeMode)
        mode.selectedSegment = 0
        search.placeholderString = "Filter headings"
        search.delegate = self
        search.sendsWholeSearchString = true
        search.target = self
        search.action = #selector(firstMatch)
        table.frame = NSRect(x: 0, y: 0, width: 240, height: 300)
        let column = NSTableColumn(identifier: .init("heading"))
        column.width = 240
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 29
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(choose)
        table.autoresizingMask = [.width]
        scroll.documentView = table
        report.frame = NSRect(x: 0, y: 0, width: 240, height: 300)
        report.isVerticallyResizable = true
        report.isEditable = false
        report.font = .systemFont(ofSize: 13)
        report.autoresizingMask = [.width]
        report.textContainer?.widthTracksTextView = true
        report.textContainerInset = NSSize(width: 4, height: 6)
        stats.documentView = report
        stats.isHidden = true
        section.font = .systemFont(ofSize: 12, weight: .medium)
        section.lineBreakMode = .byTruncatingMiddle
        section.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        empty.textColor = .secondaryLabelColor
        for item in [mode, search, scroll, stats, section, empty] as [NSView] {
            view.addSubview(item)
            item.translatesAutoresizingMaskIntoConstraints = false
            if item !== empty {
                item.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10).isActive = true
                item.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10).isActive = true
            }
        }
        for pane in [scroll, stats] {
            pane.hasVerticalScroller = true
            pane.bottomAnchor.constraint(equalTo: section.topAnchor, constant: -8).isActive = true
        }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            view.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            mode.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            search.topAnchor.constraint(equalTo: mode.bottomAnchor, constant: 10),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            stats.topAnchor.constraint(equalTo: mode.bottomAnchor, constant: 10),
            section.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -9),
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 18)
        ])
    }

    @objc func changeMode() {
        stats.isHidden = !showsStats
        scroll.isHidden = showsStats
        search.isHidden = showsStats
        refresh()
        selectionChanged?()
    }

    func set(_ result: DocumentOutline?, for doc: EditorDocument?) {
        if document !== doc { search.stringValue = "" }
        document = doc
        model = result
        current = nil
        section.stringValue = ""
        refresh()
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }
    private func refresh() {
        rows = model?.rows(query: search.stringValue, folded: document?.foldedHeadings ?? []) ?? []
        positions = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1, $0) })
        table.reloadData()
        highlight()
        empty.isHidden = showsStats || !rows.isEmpty
        empty.stringValue = model == nil ? (document == nil ? "No document" : "Analyzing…") :
            (search.stringValue.isEmpty ? "No headings" : "No matches")
        displayReport()
    }

    func follow(_ line: Int) {
        let next = model?.current(line)
        guard next != current else { return }
        current = next
        section.stringValue = ""
        if let next, let h = model?.headings[next] {
            section.stringValue = "\(h.title)  ·  \(h.words) words"
        }
        highlight()
    }

    private func highlight() {
        var index = current
        while let i = index {
            if let row = positions[i] {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                if search.stringValue.isEmpty { table.scrollRowToVisible(row) }
                return
            }
            index = model?.headings[i].parent
        }
        table.deselectAll(nil)
    }

    private func displayReport() {
        guard showsStats else { return }
        report.string = model.map { "DOCUMENT\n\n" + $0.summary + selection } ?? (document == nil ? "No document" : "Analyzing…")
    }

    @objc private func firstMatch() {
        guard NSApp.currentEvent?.type == .keyDown, let first = rows.first, let model else { return }
        jump?(model.headings[first].line)
    }
    @objc private func choose() {
        let row = table.clickedRow
        guard rows.indices.contains(row), let model else { return }
        jump?(model.headings[rows[row]].line)
    }
    @objc private func fold(_ button: NSButton) {
        guard let model, let document else { return }
        let key = model.headings[button.tag].key
        if !document.foldedHeadings.insert(key).inserted { document.foldedHeadings.remove(key) }
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let model else { return nil }
        let index = rows[row], h = model.headings[index]
        let title = NSTextField(labelWithString: h.title)
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: 13, weight: h.level == 1 ? .semibold : .regular)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let count = NSTextField(labelWithString: String(h.words))
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .secondaryLabelColor
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets.left = CGFloat(h.level - 1) * 10
        if index + 1 < model.headings.count, model.headings[index + 1].parent == index, search.stringValue.isEmpty {
            let button = NSButton(title: "", target: self, action: #selector(fold(_:)))
            button.bezelStyle = .disclosure
            button.setButtonType(.onOff)
            button.state = document?.foldedHeadings.contains(h.key) == true ? .off : .on
            button.tag = index
            button.setAccessibilityLabel("Toggle " + h.title)
            stack.addArrangedSubview(button)
        }
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(count)
        stack.toolTip = "H\(h.level) · Line \(h.line + 1) · \(h.title) · \(h.words) words"
        return stack
    }
}
