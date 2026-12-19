import AppKit
import UniformTypeIdentifiers

@MainActor
final class EditorWindowController: NSWindowController, NSMenuItemValidation, NSWindowDelegate, NSTextViewDelegate, NSToolbarDelegate {
    private enum ToolbarID {
        static let toggleSidebar = NSToolbarItem.Identifier("vavrio.toggleSidebar")
        static let openFolder = NSToolbarItem.Identifier("vavrio.openFolder")
        static let newDocument = NSToolbarItem.Identifier("vavrio.newDocument")
        static let quickOpen = NSToolbarItem.Identifier("vavrio.quickOpen")
        static let save = NSToolbarItem.Identifier("vavrio.save")
        static let viewMode = NSToolbarItem.Identifier("vavrio.viewMode")
    }
    private var textView: NSTextView?
    private let emptySession = DocumentSession()
    private var session: DocumentSession { active?.session ?? emptySession }
    private(set) var documents: [EditorDocument] = []
    private(set) var active: EditorDocument?
    private let editorHost = NSView()
    private var tabBar: WorkspaceTabBar!
    enum ViewMode: Int, CaseIterable { case source = 0, split = 1, reader = 2 }
    let reader = MarkdownReader()
    private let workspaceSplit = NSSplitView()
    private let sidebarContainer = NSVisualEffectView()
    private let documentSplit = NSSplitView()
    private(set) var viewMode: ViewMode = .source
    private(set) var sidebarVisible = true
    private var sidebarWidth: CGFloat = 270
    private struct WorkspaceLayout {
        let sidebarWidth: CGFloat?
        let toolbarVisible: Bool
        let mode: ViewMode
        let sourceWidth: CGFloat
    }
    private var previousLayout: WorkspaceLayout?
    var distractionFree: Bool { previousLayout != nil }
    private(set) var paragraphFocus = false
    private(set) var typewriterScrolling = false
    private let statusBar = NSView()
    private let statusTopDivider = NSBox()
    private var belowTabs: NSLayoutConstraint!
    private var aboveStatus: NSLayoutConstraint!
    private var fullTop: NSLayoutConstraint!
    private var fullBottom: NSLayoutConstraint!
    var statusVisible: Bool { !statusBar.isHidden }
    var tabsVisible: Bool { !tabBar.isHidden }

    private let preferenceStore: UserDefaults?
    private(set) var preferences: WritingPreferences
    var writingLayout: Bool { preferences.centered }
    private var readerVisible: Bool { viewMode != .source }
    private(set) var syncScrollEnabled = true
    private var viewModeControl: NSSegmentedControl?
    private nonisolated(unsafe) var editorScrollObserver: NSObjectProtocol?
    private var isSyncingEditorScroll = false
    private struct StatsKey: Equatable {
        let id: UUID
        let revision: UInt64
    }
    let outlinePanel = OutlinePanel()
    private let outlineWorker = OutlineWorker()
    private var outlineKey: StatsKey?
    private var outlineTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var outlineWidth: CGFloat = 260
    private var restoreOutline = false
    private struct Place: Equatable { let id: UUID; let line: Int; let offset: Int }
    private var past = [Place]()
    private var future = [Place]()
    private var restoringPlace = false
    private var statsKey: StatsKey?
    private var statsIndex: WritingStats.Index?
    private let statsWorker = WritingStatsWorker()
    private var statsTask: Task<Void, Never>?
    private(set) var writingStats: WritingStats?
    private let browser = MarkdownBrowser()
    private enum OperationKind { case open, reload, save }
    private var operation: (kind: OperationKind, document: EditorDocument)?
    var busy: Bool { operation != nil || documents.contains { $0.session.isWorking } }
    var transitioning: Bool { transitionActive }
    private var canStartOperation: Bool { !busy && !transitionActive }
    private var canSelectLoaded: Bool { !transitionActive && operation?.kind != .save }
    private var readDocument: EditorDocument? {
        guard let operation, operation.kind != .save else { return nil }
        return operation.document
    }
    private var lastReadStatus: String?
    private var workspaceTitleLabel: NSTextField?
    private var refreshButton: NSButton?
    private var editorUndoManager: UndoManager { active?.undoManager ?? emptyUndoManager }
    private let emptyUndoManager = UndoManager()
    private var openButton: NSButton?
    private var newButton: NSButton?
    private var quickOpenButton: NSButton?
    private var saveButton: NSButton?
    private var cancelButton: NSButton?
    private var statusLabel: NSTextField?
    private var statsLabel: NSTextField?
    private var transitionActive = false
    private(set) var navigationPalette: NavigationPalette?
    private static var markdownContentTypes: [UTType] {
        let types = ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.plainText] : types
    }
    private var pendingExternalURLs: [URL] = []
    private var scanWorker: Task<WorkspaceFileScan, Never>?
    private var scanToken: UUID?
    private let scanFiles: @Sendable (URL) -> WorkspaceFileScan
    private var allowClose = false
    private var allowTermination = false

    enum UnsavedDecision { case save, discard, cancel }
    private let decision: (@MainActor (EditorDocument) async -> UnsavedDecision)?
    private let read: @Sendable (URL) throws -> TextFile
    private let readTimeout: Duration
    private let reloadDecision: (@MainActor (EditorDocument) async -> Bool)?
    private var untitledCounter = 0
    private let chooseDestination: (@MainActor (EditorDocument) async -> URL?)?
    private let createFile: @Sendable (URL, String, Bool) async -> FileCreationResult
    private let presentAlert: (@MainActor (String, String) async -> Void)?
    init(preferenceStore: UserDefaults? = nil,
         decision: (@MainActor (EditorDocument) async -> UnsavedDecision)? = nil,
         read: @escaping @Sendable (URL) throws -> TextFile = TextFileReader.read,
         readTimeout: Duration = .seconds(10),
         reloadDecision: (@MainActor (EditorDocument) async -> Bool)? = nil,
         presentAlert: (@MainActor (String, String) async -> Void)? = nil,
         chooseDestination: (@MainActor (EditorDocument) async -> URL?)? = nil,
         scanFiles: @escaping @Sendable (URL) -> WorkspaceFileScan = { WorkspaceNavigation.scan($0) },
         createFile: @escaping @Sendable (URL, String, Bool) async -> FileCreationResult = {
             await TextFileCreator.create($0, text: $1, hasUTF8BOM: $2)
         }) {
        self.preferenceStore = preferenceStore
        preferences = WritingPreferences.load(from: preferenceStore)
        self.decision = decision
        self.scanFiles = scanFiles
        self.chooseDestination = chooseDestination; self.createFile = createFile
        self.read = read; self.readTimeout = readTimeout
        self.reloadDecision = reloadDecision; self.presentAlert = presentAlert
        super.init(window: nil)
        reader.textView.apply(preferences)
        configureWindow(show: false)
    }
    required init?(coder: NSCoder) { fatalError("Use init(decision:)") }
    deinit {
        if let editorScrollObserver {
            NotificationCenter.default.removeObserver(editorScrollObserver)
        }
    }

    func configureWindow(show: Bool) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 640, height: 320)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.delegate = self

        let toolbar = NSToolbar(identifier: "VavrioMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        let container = NSView()

        // Full-height translucent macOS sidebar
        sidebarContainer.material = .sidebar
        sidebarContainer.blendingMode = .behindWindow
        sidebarContainer.state = .followsWindowActiveState

        let sidebarHeader = NSView()
        let wsTitle = NSTextField(labelWithString: "WORKSPACE")
        wsTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        wsTitle.textColor = .secondaryLabelColor
        wsTitle.lineBreakMode = .byTruncatingMiddle
        wsTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        workspaceTitleLabel = wsTitle

        let refresh = NSButton()
        refresh.isBordered = false
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh Explorer")
        refresh.symbolConfiguration = .init(pointSize: 11.5, weight: .medium)
        refresh.contentTintColor = .secondaryLabelColor
        refresh.toolTip = "Refresh Explorer"
        refresh.target = self
        refresh.action = #selector(refreshFolder(_:))
        refreshButton = refresh

        let sidebarDivider = NSBox()
        sidebarDivider.boxType = .separator

        for view in [wsTitle, refresh] {
            view.translatesAutoresizingMaskIntoConstraints = false
            sidebarHeader.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebarHeader.heightAnchor.constraint(equalToConstant: 34),
            wsTitle.leadingAnchor.constraint(equalTo: sidebarHeader.leadingAnchor, constant: 14),
            wsTitle.centerYAnchor.constraint(equalTo: sidebarHeader.centerYAnchor),
            wsTitle.trailingAnchor.constraint(lessThanOrEqualTo: refresh.leadingAnchor, constant: -6),
            refresh.trailingAnchor.constraint(equalTo: sidebarHeader.trailingAnchor, constant: -10),
            refresh.centerYAnchor.constraint(equalTo: sidebarHeader.centerYAnchor),
            refresh.widthAnchor.constraint(equalToConstant: 22),
            refresh.heightAnchor.constraint(equalToConstant: 22)
        ])

        for view in [sidebarHeader, sidebarDivider, browser.view] {
            view.translatesAutoresizingMaskIntoConstraints = false
            sidebarContainer.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebarHeader.topAnchor.constraint(equalTo: sidebarContainer.topAnchor),
            sidebarHeader.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            sidebarHeader.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            sidebarDivider.topAnchor.constraint(equalTo: sidebarHeader.bottomAnchor),
            sidebarDivider.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            sidebarDivider.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            browser.view.topAnchor.constraint(equalTo: sidebarDivider.bottomAnchor),
            browser.view.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            browser.view.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            browser.view.bottomAnchor.constraint(equalTo: sidebarContainer.bottomAnchor)
        ])
        sidebarContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        sidebarContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 520).isActive = true

        // Right workspace pane: editor-scoped tab bar + document split + writing status bar
        let rightPane = NSView()
        tabBar = WorkspaceTabBar(target: self, addAction: #selector(newDocument(_:)))

        documentSplit.isVertical = true
        documentSplit.dividerStyle = .thin
        documentSplit.addArrangedSubview(editorHost)
        documentSplit.addArrangedSubview(reader.view)
        reader.view.isHidden = true
        reader.onTopSourceLineChanged = { [weak self] line in
            if self?.outlinePanel.view.isHidden == false { self?.outlinePanel.follow(Int(line)) }
            self?.syncEditorScroll(toSourceLine: line)
        }
        reader.onScrollFractionChanged = { [weak self] fraction in
            self?.syncEditorScroll(fraction: fraction)
        }
        editorHost.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        statusTopDivider.boxType = .separator
        let status = NSTextField(labelWithString: session.status)
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let cancelButton = NSButton(title: "Cancel Read", target: self, action: #selector(cancelRead(_:)))
        cancelButton.controlSize = .small
        cancelButton.bezelStyle = .rounded
        cancelButton.isHidden = true
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stats = NSTextField(labelWithString: "")
        stats.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        stats.textColor = .secondaryLabelColor
        stats.lineBreakMode = .byTruncatingTail
        stats.alignment = .right
        stats.setContentHuggingPriority(.required, for: .horizontal)
        stats.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let statusGroup = NSStackView(views: [status, cancelButton])
        statusGroup.spacing = 8
        statusGroup.alignment = .centerY
        for view in [statusGroup, stats] {
            view.translatesAutoresizingMaskIntoConstraints = false
            statusBar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            statusBar.heightAnchor.constraint(equalToConstant: 26),
            statusGroup.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 12),
            statusGroup.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusGroup.trailingAnchor.constraint(lessThanOrEqualTo: stats.leadingAnchor, constant: -12),
            statusGroup.widthAnchor.constraint(greaterThanOrEqualTo: statusBar.widthAnchor, multiplier: 0.4),
            stats.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -12),
            stats.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor)
        ])

        for view in [tabBar!, documentSplit, statusTopDivider, statusBar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rightPane.addSubview(view)
        }
        belowTabs = documentSplit.topAnchor.constraint(equalTo: tabBar.bottomAnchor)
        aboveStatus = documentSplit.bottomAnchor.constraint(equalTo: statusTopDivider.topAnchor)
        fullTop = documentSplit.topAnchor.constraint(equalTo: rightPane.topAnchor)
        fullBottom = documentSplit.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: rightPane.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            belowTabs,
            documentSplit.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            documentSplit.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            aboveStatus,
            statusTopDivider.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            statusTopDivider.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            statusTopDivider.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor)
        ])

        workspaceSplit.isVertical = true
        workspaceSplit.dividerStyle = .thin
        workspaceSplit.addArrangedSubview(sidebarContainer)
        workspaceSplit.addArrangedSubview(rightPane)
        workspaceSplit.addArrangedSubview(outlinePanel.view)
        workspaceSplit.setHoldingPriority(.init(260), forSubviewAt: 2)
        outlinePanel.jump = { [weak self] line in self?.jump(to: line) }
        outlinePanel.selectionChanged = { [weak self] in self?.updateSelectionReport() }
        NotificationCenter.default.addObserver(self, selector: #selector(readerSelectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: reader.textView)
        // Hold the sidebar steady on window resize, below AppKit's divider-drag priority (490).
        workspaceSplit.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        workspaceSplit.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        workspaceSplit.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(workspaceSplit)
        NSLayoutConstraint.activate([
            workspaceSplit.topAnchor.constraint(equalTo: container.topAnchor),
            workspaceSplit.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            workspaceSplit.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            workspaceSplit.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        browser.onOpen = { [weak self] url in self?.openURL(url) }
        browser.onError = { [weak self] message in
            self?.statusLabel?.stringValue = "Couldn’t read folder: " + message
        }

        window.contentView = container
        self.window = window
        self.cancelButton = cancelButton
        self.statusLabel = status
        self.statsLabel = stats
        container.layoutSubtreeIfNeeded()
        workspaceSplit.setPosition(sidebarWidth, ofDividerAt: 0)
        window.center()
        if show { window.makeKeyAndOrderFront(nil) }
        window.makeFirstResponder(self.textView)
        updateUI()
        if show { NSApplication.shared.activate() }
    }

    // MARK: - NSToolbarDelegate
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ToolbarID.toggleSidebar, ToolbarID.openFolder, ToolbarID.newDocument, .flexibleSpace,
         ToolbarID.quickOpen, ToolbarID.save, ToolbarID.viewMode]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case ToolbarID.toggleSidebar:
            let button = NSButton(image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle Sidebar")!,
                                  target: self, action: #selector(toggleSidebar(_:)))
            button.bezelStyle = .texturedRounded
            button.toolTip = "Toggle Sidebar (⌥⌘S)"
            item.label = "Sidebar"
            item.view = button
        case ToolbarID.openFolder:
            let button = NSButton(image: NSImage(systemSymbolName: "folder", accessibilityDescription: "Open Folder")!,
                                  target: self, action: #selector(openFolder(_:)))
            button.bezelStyle = .texturedRounded
            button.toolTip = "Open Folder (⇧⌘O)"
            item.label = "Open Folder"
            item.view = button
            openButton = button
        case ToolbarID.newDocument:
            let button = NSButton(image: NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "New Document")!,
                                  target: self, action: #selector(newDocument(_:)))
            button.bezelStyle = .texturedRounded
            button.toolTip = "New Markdown Document (⌘N)"
            item.label = "New"
            item.view = button
            newButton = button
        case ToolbarID.quickOpen:
            let button = NSButton(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Quick Open")!,
                                  target: self, action: #selector(quickOpen(_:)))
            button.bezelStyle = .texturedRounded
            button.toolTip = "Quick Open (⌘P)"
            item.label = "Quick Open"
            item.view = button
            quickOpenButton = button
        case ToolbarID.save:
            let button = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Save")!,
                                  target: self, action: #selector(saveDocument(_:)))
            button.bezelStyle = .texturedRounded
            button.toolTip = "Save (⌘S)"
            item.label = "Save"
            item.view = button
            saveButton = button
        case ToolbarID.viewMode:
            let modeControl = NSSegmentedControl(labels: ["Source", "Split", "Reader"], trackingMode: .selectOne,
                                                 target: self, action: #selector(viewModeSegmentChanged(_:)))
            modeControl.selectedSegment = viewMode.rawValue
            modeControl.toolTip = "Switch between Source, Split, and Reader views (⇧⌘R)"
            item.label = "View"
            item.view = modeControl
            viewModeControl = modeControl
        default:
            return nil
        }
        return item
    }

    @objc func toggleWritingLayout(_ sender: Any?) {
        guard !transitionActive, active?.textView.hasMarkedText() != true else { return }
        var next = preferences
        next.centered.toggle()
        applyPreferences(next)
    }

    func applyPreferences(_ value: WritingPreferences) {
        guard !transitionActive, active?.textView.hasMarkedText() != true else { return }
        let next = value.bounded
        guard next != preferences else { return }
        let reformatReader = preferences.family != next.family || preferences.size != next.size
            || preferences.spacing != next.spacing
        preferences = next
        preferences.save(to: preferenceStore)
        isSyncingEditorScroll = true
        active?.apply(preferences)
        reader.textView.apply(preferences)
        if reformatReader && readerVisible && active != nil {
            reader.suspend()
            reader.update(session.text)
        }
        isSyncingEditorScroll = false
        syncReaderScrollFromActiveEditor()
    }

    @objc func showWritingSettings(_ sender: Any?) {
        guard canStartOperation, let window, active?.textView.hasMarkedText() != true else { return }
        transitionActive = true
        updateUI()
        let sheet = WritingPreferencesSheet(preferences)
        let alert = NSAlert()
        alert.messageText = "Writing Settings"
        alert.informativeText = "Choose how documents appear in Vavrio. Your Markdown stays unchanged."
        alert.accessoryView = sheet
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.transitionActive = false
            if response == .alertFirstButtonReturn { self.applyPreferences(sheet.preferences) }
            self.updateUI()
            window.makeFirstResponder(self.viewMode == .reader ? self.reader.textView : self.textView)
            self.drainPendingExternalURLs()
        }
    }

    @objc func toggleDistractionFree(_ sender: Any?) {
        guard !transitionActive, let window, let active, !active.textView.hasMarkedText() else { return }
        if distractionFree { restoreWorkspace(); return }
        guard canStartOperation, session.canEdit else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let anchor = active.textView.topVisibleCharacter()
        previousLayout = WorkspaceLayout(sidebarWidth: sidebarVisible ? sidebarContainer.frame.width : nil,
                                         toolbarVisible: window.toolbar?.isVisible == true,
                                         mode: viewMode, sourceWidth: editorHost.frame.width)
        restoreOutline = !outlinePanel.view.isHidden
        if restoreOutline { setOutline(false) }
        window.toolbar?.isVisible = false
        sidebarVisible = false
        sidebarContainer.isHidden = true
        tabBar.isHidden = true
        belowTabs.isActive = false
        fullTop.isActive = true
        workspaceSplit.adjustSubviews()
        applyViewMode(.source)
        window.contentView?.layoutSubtreeIfNeeded()
        active.textView.restoreTopCharacter(anchor)
        active.textView.selectionMoved()
    }

    private func restoreWorkspace() {
        guard let previous = previousLayout else { return }
        let anchor = active?.textView.topVisibleCharacter()
        previousLayout = nil
        if restoreOutline { setOutline(true) }
        window?.toolbar?.isVisible = previous.toolbarVisible
        sidebarVisible = previous.sidebarWidth != nil
        sidebarContainer.isHidden = !sidebarVisible
        tabBar.isHidden = false
        fullTop.isActive = false
        belowTabs.isActive = true
        workspaceSplit.adjustSubviews()
        if let width = previous.sidebarWidth { workspaceSplit.setPosition(width, ofDividerAt: 0) }
        window?.contentView?.layoutSubtreeIfNeeded()
        applyViewMode(previous.mode)
        if previous.mode == .split {
            documentSplit.setPosition(min(previous.sourceWidth, documentSplit.bounds.width - 150), ofDividerAt: 0)
        }
        window?.contentView?.layoutSubtreeIfNeeded()
        if let anchor { active?.textView.restoreTopCharacter(anchor) }
        active?.textView.selectionMoved()
    }

    private func updateStatusVisibility() {
        // Read cancellation, save uncertainty and recovery details must stay reachable.
        let hidden = distractionFree && !busy && !session.uncertainSave && session.recoveryDirectory == nil
            && lastReadStatus == nil && (session.isUntitled || session.file?.saveEligibility.baseline != nil)
        guard statusBar.isHidden != hidden else { return }
        statusBar.isHidden = hidden
        statusTopDivider.isHidden = hidden
        (hidden ? aboveStatus : fullBottom)?.isActive = false
        (hidden ? fullBottom : aboveStatus)?.isActive = true
    }

    @objc func toggleParagraphFocus(_ sender: Any?) {
        guard !transitionActive, viewMode != .reader, session.canEdit else { return }
        paragraphFocus.toggle()
        active?.textView.setFocusOptions(paragraph: paragraphFocus, typewriter: typewriterScrolling)
    }

    @objc func toggleTypewriter(_ sender: Any?) {
        guard !transitionActive, viewMode != .reader, session.canEdit else { return }
        typewriterScrolling.toggle()
        active?.textView.setFocusOptions(paragraph: paragraphFocus, typewriter: typewriterScrolling)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        guard !transitionActive, !distractionFree else { return }
        if sidebarVisible { sidebarWidth = sidebarContainer.frame.width }
        sidebarVisible.toggle()
        sidebarContainer.isHidden = !sidebarVisible
        workspaceSplit.adjustSubviews()
        if sidebarVisible { workspaceSplit.setPosition(sidebarWidth, ofDividerAt: 0) }
    }

    private func updateWritingStats() {
        defer { updateOutline() }
        guard let active, active.session.canEdit else {
            statsTask?.cancel()
            statsKey = nil
            statsIndex = nil
            displayStats(nil)
            return
        }
        let key = StatsKey(id: active.id, revision: active.session.revision)
        if statsKey != key {
            statsTask?.cancel()
            if statsKey?.id != key.id { displayStats(nil) }
            statsKey = key
            statsIndex = nil
            let text = active.session.text
            if text.utf8.count > 8_192 {
                statsTask = Task { [weak self, statsWorker] in
                    do {
                        try await Task.sleep(for: .milliseconds(120))
                        let index = try await statsWorker.index(text)
                        guard !Task.isCancelled, let self, self.statsKey == key else { return }
                        self.statsIndex = index
                        self.updateWritingStats()
                    } catch { return } // Superseded by another edit or tab.
                }
                return
            }
            statsIndex = WritingStats.Index(text)
        }
        if let statsIndex {
            displayStats(statsIndex.stats(at: active.textView.selectedRange().location))
        }
    }

    private func displayStats(_ stats: WritingStats?) {
        guard stats != writingStats else { return }
        writingStats = stats
        statsLabel?.stringValue = stats?.formattedSummary ?? ""
        statsLabel?.toolTip = stats?.formattedSummary
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { editorUndoManager }
    func textDidChange(_ notification: Notification) {
        guard let source = notification.object as? NSTextView,
              let document = documents.first(where: { $0.textView === source }) else { return }
        document.session.edit(source.string)
        document.scheduleHighlight()
        document.textView.selectionMoved()
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let source = notification.object as? NSTextView, source === active?.textView else { return }
        updateWritingStats()
        active?.textView.selectionMoved()
    }
    private var canFormat: Bool {
        guard !transitionActive, viewMode != .reader, let view = active?.textView, view.isEditable,
              !view.hasMarkedText(), view.selectedRanges.count == 1 else { return false }
        if let responder = window?.firstResponder as? NSTextView { return responder === view }
        return true
    }

    @discardableResult
    private func performMarkdownEdit(_ action: MarkdownEdit.Action) -> Bool {
        guard canFormat, let view = active?.textView,
              let edit = MarkdownEdit.make(action, text: view.string, selection: view.selectedRange()) else { return false }
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return true }
        view.replaceCharacters(in: edit.range, with: edit.replacement)
        view.setSelectedRange(edit.selection)
        view.didChangeText()
        view.breakUndoCoalescing()
        view.scrollRangeToVisible(edit.selection)
        return true
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === active?.textView else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)) where distractionFree && !textView.hasMarkedText() && !transitionActive:
            restoreWorkspace()
            return true
        case #selector(NSResponder.insertNewline(_:)): return performMarkdownEdit(.newLine)
        case #selector(NSResponder.insertTab(_:)): return performMarkdownEdit(.indent)
        case #selector(NSResponder.insertBacktab(_:)): return performMarkdownEdit(.outdent)
        default: return false
        }
    }

    @objc func toggleBold(_ sender: Any?) { performMarkdownEdit(.wrap("**")) }
    @objc func toggleItalic(_ sender: Any?) { performMarkdownEdit(.wrap("*")) }
    @objc func toggleInlineCode(_ sender: Any?) { performMarkdownEdit(.wrap("`")) }
    @objc func toggleStrike(_ sender: Any?) { performMarkdownEdit(.wrap("~~")) }
    @objc func insertMarkdownLink(_ sender: Any?) { performMarkdownEdit(.link) }

    func undoManager(for view: NSTextView) -> UndoManager? {
        documents.first { $0.textView === view }?.undoManager
    }
    private func updateUI() {
        window?.title = active.map { "\($0.displayName) — Vavrio" } ?? "Vavrio — Open a File (⌘O)"
        window?.representedURL = session.file?.url
        window?.isDocumentEdited = documents.contains { $0.session.isDirty }
        for document in documents { document.textView.isEditable = document.session.canEdit && !transitionActive }
        workspaceTitleLabel?.stringValue = browser.rootURL?.lastPathComponent.uppercased() ?? "WORKSPACE"
        openButton?.isEnabled = canStartOperation
        newButton?.isEnabled = canStartOperation
        quickOpenButton?.isEnabled = canStartOperation
        tabBar?.addButton.isEnabled = canStartOperation
        refreshButton?.isEnabled = canStartOperation && browser.rootURL != nil
        viewModeControl?.isEnabled = !transitionActive
        viewModeControl?.selectedSegment = viewMode.rawValue
        saveButton?.isEnabled = session.canInvokeSave && !transitionActive && !busy
        updateStatusVisibility()
        let isLoading = readDocument?.session.isLoading == true
        cancelButton?.isHidden = !isLoading
        cancelButton?.isEnabled = isLoading && !transitionActive
        if let document = readDocument {
            statusLabel?.stringValue = "\(document.displayName): \(document.session.status)"
        } else {
            let emptyStatus = browser.rootURL == nil ? "Open a folder or Markdown file to start."
                : "Select a Markdown file in the workspace or use Quick Open (⌘P)."
            statusLabel?.stringValue = lastReadStatus ?? (active == nil ? emptyStatus : session.status)
        }
        statusLabel?.toolTip = statusLabel?.stringValue
        updateWritingStats()
        if readerVisible {
            if active != nil { reader.update(session.text) } else { reader.clear() }
        }
        for (index, tab) in (tabBar?.tabViews ?? []).enumerated() where documents.indices.contains(index) {
            let document = documents[index]
            tab.configure(
                title: document.displayName,
                toolTip: document.url?.path ?? document.displayName,
                isActive: document === active,
                isDirty: document.session.isDirty,
                canSelect: canSelectLoaded && document.session.canEdit,
                canClose: canStartOperation
            )
        }
    }
    @objc func openDocument(_ sender: Any?) {
        guard let window, !busy, !transitionActive else { return }
        transitionActive = true; updateUI()
        Task {
            let panel = NSOpenPanel()
            panel.title = "Open Markdown File"
            panel.allowedContentTypes = Self.markdownContentTypes
            panel.message = "Open an existing UTF-8 Markdown (.md, .markdown) file, up to 2 MiB."
            panel.canChooseFiles = true; panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            let response = await panel.beginSheetModal(for: window)
            panel.orderOut(nil)
            guard response == .OK, let url = panel.url else {
                transitionActive = false; updateUI(); return
            }
            transitionActive = false
            openURL(url)
        }
    }
    @objc func openFolder(_ sender: Any?) {
        guard let window, !transitionActive, !busy else { return }
        transitionActive = true; updateUI()
        Task {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            let response = await panel.beginSheetModal(for: window)
            panel.orderOut(nil)
            transitionActive = false
            if response == .OK, let url = panel.url { openWorkspace(url) }
            updateUI()
        }
    }
    func openWorkspace(_ url: URL) {
        guard canStartOperation else { return }
        browser.open(url)
        workspaceTitleLabel?.toolTip = url.path
        updateUI()
    }
    @objc func refreshFolder(_ sender: Any?) {
        guard canStartOperation, browser.rootURL != nil else { return }
        browser.refresh()
    }
    private func existingDocument(for url: URL) -> EditorDocument? {
        let canonical = TextFileCreator.canonicalDestination(url)
        return documents.first { doc in
            guard let docURL = doc.url else { return false }
            return TextFileCreator.canonicalDestination(docURL) == canonical
        }
    }
    @discardableResult
    func openExternalURLs(_ urls: [URL]) -> Bool {
        var accepted = false
        for raw in urls where raw.isFileURL {
            guard MarkdownFileType.isMarkdownURL(raw) else { continue }
            let canonical = TextFileCreator.canonicalDestination(raw)
            if !pendingExternalURLs.contains(canonical) {
                pendingExternalURLs.append(canonical)
            }
            accepted = true
        }
        if !accepted, !urls.isEmpty {
            lastReadStatus = "Vavrio currently opens Markdown (.md, .markdown) files."
            updateUI()
            return false
        }
        drainPendingExternalURLs()
        return accepted
    }
    private func drainPendingExternalURLs() {
        while canStartOperation, !pendingExternalURLs.isEmpty {
            let next = pendingExternalURLs.removeFirst()
            if let existing = existingDocument(for: next) {
                select(existing)
                continue
            }
            openURL(next)
            return
        }
    }
    func openURL(_ url: URL) {
        guard !transitionActive, MarkdownFileType.isMarkdownURL(url) else { return }
        let url = url.standardizedFileURL
        if let existing = existingDocument(for: url) {
            select(existing); return
        }
        guard canStartOperation else { return }
        let previous = active
        let document = EditorDocument(url: url)
        operation = (.open, document)
        documents.append(document)
        document.textView.delegate = self
        document.session.didChange = { [weak self] in self?.updateUI() }
        rebuildTabs()
        show(document)
        beginRead(document, kind: .open, previous: previous)
    }
    private func beginRead(_ document: EditorDocument, kind: DocumentSession.ReadKind,
                           previous: EditorDocument? = nil) {
        lastReadStatus = nil
        updateUI()
        guard let url = document.url else { operation = nil; updateUI(); drainPendingExternalURLs(); return }
        Task {
            let outcome = await document.session.open(url, kind: kind,
                                                       timeout: readTimeout, read: read)
            if outcome == .loaded {
                document.finishOpening()
                document.textView.string = document.session.text
                document.scheduleHighlight(immediate: true)
                document.undoManager.removeAllActions()
                document.textView.setSelectedRange(NSRange(location: 0, length: 0))
                document.scrollView.contentView.scroll(to: .zero)
                document.scrollView.reflectScrolledClipView(document.scrollView.contentView)
            } else {
                lastReadStatus = "\(document.displayName): \(document.session.status)"
                if outcome == .failed {
                    await alert(kind == .reload ? "Couldn’t Reload File" : "Couldn’t Open File",
                                "\(document.url?.path ?? document.displayName)\n\(document.session.status)")
                }
                if kind == .open { remove(document, preferred: previous) }
            }
            operation = nil
            updateUI()
            drainPendingExternalURLs()
        }
    }
    @objc func reloadDocument(_ sender: Any?) {
        guard canStartOperation, let document = active, document.session.file != nil else { return }
        if !document.session.isDirty {
            operation = (.reload, document)
            beginRead(document, kind: .reload)
            return
        }
        transitionActive = true; updateUI()
        Task {
            let approved: Bool
            if let reloadDecision { approved = await reloadDecision(document) }
            else if let window {
                let prompt = NSAlert()
                prompt.messageText = "Reload \(document.displayName) from disk?"
                prompt.informativeText = "A successful reload replaces your editor contents and clears undo history. Copy any edits you want to retain first."
                    + (document.session.uncertainSave ? " The previous save outcome is uncertain; the disk may already contain the attempted save." : "")
                prompt.addButton(withTitle: "Cancel")
                prompt.addButton(withTitle: "Discard Edits and Reload")
                prompt.buttons[0].keyEquivalent = "\r"
                prompt.buttons[1].hasDestructiveAction = true
                approved = await prompt.beginSheetModal(for: window) == .alertSecondButtonReturn
            } else { approved = false }
            transitionActive = false
            if approved {
                operation = (.reload, document)
                beginRead(document, kind: .reload)
            } else { updateUI() }
        }
    }
    @objc func revealRecoveryFolder(_ sender: Any?) {
        guard canStartOperation, let directory = active?.session.recoveryDirectory else { return }
        transitionActive = true; updateUI()
        Task {
            let available = await Task.detached {
                (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }.value
            if available { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
            else { await alert("Recovery Folder Unavailable", "The recorded folder is unavailable: \(directory.path). It has not been recreated or deleted.") }
            transitionActive = false; updateUI()
        }
    }
    private func rebuildTabs() {
        tabBar.rebuild(count: documents.count, target: self,
                       selectAction: #selector(selectTab(_:)),
                       closeAction: #selector(closeTab(_:)))
        updateUI()
    }
    @objc func closeTab(_ sender: NSButton) {
        guard !busy, !transitionActive, documents.indices.contains(sender.tag) else { return }
        let document = documents[sender.tag]
        if !document.session.isDirty { remove(document); return }
        select(document)
        closeDocument(sender)
    }
    func setViewMode(_ mode: ViewMode) {
        guard !transitionActive else { return }
        if distractionFree {
            if mode == .source { return }
            restoreWorkspace()
        }
        applyViewMode(mode)
    }

    private func applyViewMode(_ mode: ViewMode) {
        viewMode = mode
        editorHost.isHidden = (mode == .reader)
        reader.view.isHidden = (mode == .source)
        if mode == .source { reader.suspend() }
        viewModeControl?.selectedSegment = mode.rawValue
        documentSplit.adjustSubviews()
        if mode == .split { documentSplit.setPosition(documentSplit.bounds.width / 2, ofDividerAt: 0) }
        if mode == .reader { window?.makeFirstResponder(reader.textView) }
        else { window?.makeFirstResponder(textView) }
        updateUI()
        if mode == .split && syncScrollEnabled { syncReaderScrollFromActiveEditor() }
    }
    @objc private func viewModeSegmentChanged(_ sender: NSSegmentedControl) {
        guard let mode = ViewMode(rawValue: sender.selectedSegment) else { return }
        setViewMode(mode)
    }
    @objc func toggleReader(_ sender: Any?) {
        guard !transitionActive else { return }
        setViewMode(viewMode == .source ? .split : .source)
    }
    @objc func cycleViewMode(_ sender: Any?) {
        guard !transitionActive else { return }
        let next: ViewMode = switch viewMode {
        case .source: .split
        case .split: .reader
        case .reader: .source
        }
        setViewMode(next)
    }
    @objc func showSourceOnly(_ sender: Any?) { setViewMode(.source) }
    @objc func showSplitView(_ sender: Any?) { setViewMode(.split) }
    @objc func showReaderOnly(_ sender: Any?) { setViewMode(.reader) }
    @objc func toggleSyncScroll(_ sender: Any?) {
        guard !transitionActive else { return }
        syncScrollEnabled.toggle()
        if syncScrollEnabled && viewMode == .split { syncReaderScrollFromActiveEditor() }
    }
    private func attachEditorScrollObserver(for document: EditorDocument) {
        if let editorScrollObserver {
            NotificationCenter.default.removeObserver(editorScrollObserver)
            self.editorScrollObserver = nil
        }
        document.scrollView.contentView.postsBoundsChangedNotifications = true
        editorScrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: document.scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.active?.textView.viewportChanged()
                if let self, !self.outlinePanel.view.isHidden, let active = self.active, self.viewMode != .reader,
                   let line = self.topSourceLine(in: active) { self.outlinePanel.follow(Int(line)) }
                self?.syncReaderScrollFromActiveEditor()
            }
        }
    }
    private func topSourceLine(in document: EditorDocument) -> Double? {
        let visibleY = document.scrollView.contentView.bounds.origin.y
        if visibleY <= 1 { return 0 }
        guard let statsIndex else { return nil }
        return Double(statsIndex.lineIndex(at: document.textView.topVisibleCharacter()))
    }
    private func syncReaderScrollFromActiveEditor() {
        guard viewMode == .split, syncScrollEnabled, !isSyncingEditorScroll, let active else { return }
        if let line = topSourceLine(in: active) {
            reader.syncScroll(toSourceLine: line)
        } else {
            let maxY = active.textView.bounds.height - active.scrollView.contentView.bounds.height
            let fraction = maxY > 1 ? min(1, max(0, Double(active.scrollView.contentView.bounds.origin.y / maxY))) : 0
            reader.syncScroll(fraction: fraction)
        }
    }
    private func syncEditorScroll(toSourceLine targetLine: Double) {
        guard viewMode == .split, syncScrollEnabled, !isSyncingEditorScroll, let active,
              let layoutManager = active.textView.layoutManager,
              let container = active.textView.textContainer else { return }
        layoutManager.ensureLayout(for: container)
        let maxY = active.textView.bounds.height - active.scrollView.contentView.bounds.height
        guard maxY > 1 else { return }
        guard let length = active.textView.textStorage?.length, length > 0 else { return }
        let wholeLine = max(0, Int(floor(targetLine)))
        guard let statsIndex else {
            syncEditorScroll(fraction: reader.scrollFraction())
            return
        }
        let charIndex = min(statsIndex.start(ofLine: wholeLine), length - 1)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let fractional = targetLine - floor(targetLine)
        let targetY = min(max(0, rect.origin.y + active.textView.textContainerInset.height + CGFloat(fractional) * rect.height), maxY)
        if abs(active.scrollView.contentView.bounds.origin.y - targetY) < 1 { return }
        isSyncingEditorScroll = true
        active.scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        active.scrollView.reflectScrolledClipView(active.scrollView.contentView)
        isSyncingEditorScroll = false
    }
    private func syncEditorScroll(fraction: Double) {
        guard viewMode == .split, syncScrollEnabled, !isSyncingEditorScroll, let active else { return }
        if let container = active.textView.textContainer {
            active.textView.layoutManager?.ensureLayout(for: container)
        }
        let maxY = active.textView.bounds.height - active.scrollView.contentView.bounds.height
        guard maxY > 1 else { return }
        let targetY = CGFloat(min(1, max(0, fraction))) * maxY
        if abs(active.scrollView.contentView.bounds.origin.y - targetY) < 1 { return }
        isSyncingEditorScroll = true
        active.scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        active.scrollView.reflectScrolledClipView(active.scrollView.contentView)
        isSyncingEditorScroll = false
    }
    @objc private func selectTab(_ sender: NSButton) {
        guard documents.indices.contains(sender.tag) else { updateUI(); return }
        select(documents[sender.tag])
    }
    func select(_ document: EditorDocument) {
        guard canSelectLoaded, document.session.canEdit,
              documents.contains(where: { $0 === document }) else { return }
        lastReadStatus = nil
        show(document)
    }
    private func show(_ document: EditorDocument) {
        if active !== document && !restoringPlace { remember() }
        active?.textView.breakUndoCoalescing()
        for view in editorHost.subviews { view.removeFromSuperview() }
        active = document; textView = document.textView
        browser.selectFile(document.url)
        let view = document.scrollView
        view.frame = editorHost.bounds
        view.autoresizingMask = [.width, .height]
        editorHost.addSubview(view)
        document.apply(preferences)
        document.textView.setFocusOptions(paragraph: paragraphFocus, typewriter: typewriterScrolling)
        attachEditorScrollObserver(for: document)
        window?.makeFirstResponder(viewMode == .reader ? reader.textView : textView)
        updateUI()
    }
    private func remove(_ document: EditorDocument, preferred: EditorDocument? = nil) {
        if documents.count == 1 { restoreWorkspace() }
        let wasActive = active === document
        past.removeAll { $0.id == document.id }
        future.removeAll { $0.id == document.id }
        documents.removeAll { $0 === document }
        if wasActive {
            if let editorScrollObserver {
                NotificationCenter.default.removeObserver(editorScrollObserver)
                self.editorScrollObserver = nil
            }
            document.scrollView.removeFromSuperview()
            active = nil; textView = nil
            browser.selectFile(nil)
            if let preferred, documents.contains(where: { $0 === preferred }), preferred.session.canEdit {
                show(preferred)
            } else if let next = documents.last(where: { $0.session.canEdit }) { show(next) }
        }
        rebuildTabs()
    }
    @objc func closeDocument(_ sender: Any?) {
        guard let document = active, !transitionActive, !busy else { return }
        transitionActive = true; updateUI()
        Task {
            if await confirmTransition(document) { remove(document) }
            transitionActive = false; updateUI()
        }
    }
    private func confirmAllDocuments() async -> Bool {
        for document in documents where document.session.isDirty {
            show(document)
            guard await confirmTransition(document) else { return false }
        }
        return true
    }
    @objc func saveDocument(_ sender: Any?) {
        guard canStartOperation, let document = active, document.session.canInvokeSave else { return }
        operation = (.save, document); lastReadStatus = nil; updateUI()
        Task {
            _ = await performSave(document)
            operation = nil; updateUI()
        }
    }
    @objc func newDocument(_ sender: Any?) {
        guard canStartOperation else { return }
        untitledCounter += 1
        let name = untitledCounter == 1 ? "Untitled" : "Untitled \(untitledCounter)"
        let document = EditorDocument(untitledName: name)
        documents.append(document)
        document.textView.delegate = self
        document.session.didChange = { [weak self] in self?.updateUI() }
        lastReadStatus = nil
        rebuildTabs(); show(document)
    }
    @objc func saveAsDocument(_ sender: Any?) {
        guard canStartOperation, let document = active, document.session.canSaveAs else { return }
        operation = (.save, document); lastReadStatus = nil; updateUI()
        Task {
            _ = await performSaveAs(document)
            operation = nil; updateUI()
        }
    }
    private func saveForClose(_ document: EditorDocument) async -> Bool {
        operation = (.save, document); updateUI()
        defer { operation = nil; updateUI() }
        if document.session.canInvokeSave { return await performSave(document) }
        return await performSaveAs(document)
    }
    private func performSaveAs(_ document: EditorDocument) async -> Bool {
        guard document.session.canSaveAs else { return false }
        let previousTransition = transitionActive
        transitionActive = true; updateUI()
        let selected: URL?
        if let chooseDestination { selected = await chooseDestination(document) }
        else if let window {
            let panel = NSSavePanel()
            let validator = SaveDestinationValidator()
            panel.delegate = validator
            panel.title = "Save Markdown As"
            panel.message = "Create a new private Markdown file. Existing files will not be replaced."
            panel.allowedContentTypes = Self.markdownContentTypes
            panel.allowsOtherFileTypes = false
            panel.canCreateDirectories = false
            panel.nameFieldStringValue = document.session.file == nil ? document.displayName + ".md" : document.displayName
            panel.directoryURL = document.session.file?.url.deletingLastPathComponent() ?? browser.rootURL
            let response = await panel.beginSheetModal(for: window)
            panel.orderOut(nil)
            selected = response == .OK ? panel.url : nil
            withExtendedLifetime(validator) {}
        } else { selected = nil }
        guard let selected else {
            transitionActive = previousTransition; updateUI()
            return false
        }
        let occupied = documents.compactMap { $0.url } + [document.session.uncertainDestination].compactMap { $0 }
        let (destination, reserved) = await Task.detached {
            let destination = TextFileCreator.canonicalDestination(selected)
            return (destination, occupied.contains { TextFileCreator.canonicalDestination($0) == destination })
        }.value
        // Keep path resolution off the main actor and the panel transition exclusive.
        // A close/quit transition remains exclusive during writing; ordinary Save As permits editing.
        transitionActive = previousTransition; updateUI()
        guard !reserved else {
            await alert("Choose a New Destination", FileCreationFailure.reservedDestination.localizedDescription)
            return false
        }
        guard let result = await document.session.saveAs(destination, create: createFile) else { return false }
        switch result {
        case .created(_, let warning):
            document.finishOpening()
            browser.refresh(selecting: document.url)
            rebuildTabs()
            if warning != nil { await alert("Saved — Cleanup Needed", document.session.status) }
            return !document.session.isDirty
        case .notCreated:
            await alert("Couldn’t Create File", document.session.status)
        case .uncertain:
            await alert("Creation Outcome Is Uncertain", document.session.status)
        }
        return false
    }
    @objc func cancelRead(_ sender: Any?) {
        guard !transitionActive else { return }
        readDocument?.session.cancelLoading()
    }
    @objc func undoDocument(_ sender: Any?) {
        guard !transitionActive, let active else { return }
        active.undoManager.undo()
        active.session.edit(active.textView.string)
        active.scheduleHighlight()
    }
    @objc func redoDocument(_ sender: Any?) {
        guard !transitionActive, let active else { return }
        active.undoManager.redo()
        active.session.edit(active.textView.string)
        active.scheduleHighlight()
    }
    private func performSave(_ document: EditorDocument) async -> Bool {
        let session = document.session
        if session.isUntitled { return await performSaveAs(document) }
        guard let result = await session.save() else { return false }
        switch result {
        case .saved(_, let warning):
            if warning != nil { await alert("Saved — Cleanup Needed", session.status) }
        case .notWritten: await alert("Couldn’t Save File", session.status)
        case .uncertain: await alert("Save Outcome Is Uncertain", session.status)
        }
        return !session.isDirty
    }
    private func alert(_ title: String, _ message: String) async {
        let alreadyTransitioning = transitionActive
        transitionActive = true; updateUI()
        defer { transitionActive = alreadyTransitioning; updateUI() }
        if let presentAlert { await presentAlert(title, message); return }
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title; alert.informativeText = message
        _ = await alert.beginSheetModal(for: window)
    }
    private func confirmTransition(_ document: EditorDocument) async -> Bool {
        let session = document.session
        guard let window, !session.isSaving else { return false }
        if session.isLoading { session.cancelLoading() }
        guard session.isDirty else { return true }
        if let decision {
            switch await decision(document) {
            case .save: return await saveForClose(document)
            case .discard: return true
            case .cancel: return false
            }
        }
        let alert = NSAlert()
        alert.messageText = "Save changes to \(document.displayName)?"
        alert.informativeText = "Your changes will be lost if you discard them. Cancel keeps the document open."
        alert.addButton(withTitle: session.canInvokeSave ? "Save" : "Save As…")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].isEnabled = session.canSaveAs
        let response = await alert.beginSheetModal(for: window)
        alert.window.orderOut(nil)
        switch response {
        case .alertFirstButtonReturn: return await saveForClose(document)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowClose { return true }
        guard !transitionActive, !busy else { return false }
        transitionActive = true; updateUI()
        Task {
            if await confirmAllDocuments() {
                allowClose = true; allowTermination = true
                sender.performClose(nil)
            }
            transitionActive = false; updateUI()
        }
        return false
    }
    func requestApplicationTermination(reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        if allowTermination { return .terminateNow }
        guard !transitionActive, !busy else { return .terminateCancel }
        transitionActive = true; updateUI()
        Task {
            let shouldQuit = await confirmAllDocuments()
            allowTermination = shouldQuit
            transitionActive = false; updateUI()
            reply(shouldQuit)
        }
        return .terminateLater
    }
    struct PaletteCommand {
        let title: String
        let detail: String
        let shortcut: String
        let action: Selector
    }
    var paletteCommands: [PaletteCommand] {
        [
            .init(title: "New Markdown Document", detail: "Create an untitled tab", shortcut: "⌘N", action: #selector(newDocument(_:))),
            .init(title: "Open File…", detail: "Open an existing Markdown document", shortcut: "⌘O", action: #selector(openDocument(_:))),
            .init(title: "Open Folder…", detail: "Choose a Markdown workspace", shortcut: "⇧⌘O", action: #selector(openFolder(_:))),
            .init(title: "Quick Open…", detail: "Search filenames and paths in the workspace", shortcut: "⌘P", action: #selector(quickOpen(_:))),
            .init(title: "Save", detail: "Save the active document", shortcut: "⌘S", action: #selector(saveDocument(_:))),
            .init(title: "Save As…", detail: "Create a new file and follow it in this tab", shortcut: "⇧⌘S", action: #selector(saveAsDocument(_:))),
            .init(title: "Reload from Disk", detail: "Reread the active file; confirm before discarding edits", shortcut: "", action: #selector(reloadDocument(_:))),
            .init(title: "Close Tab", detail: "Close the active tab with unsaved-edit protection", shortcut: "⌘W", action: #selector(closeDocument(_:))),
            .init(title: "Toggle Bold", detail: "Wrap text in double asterisks", shortcut: "⌘B", action: #selector(toggleBold(_:))),
            .init(title: "Toggle Italic", detail: "Wrap text in asterisks", shortcut: "⌘I", action: #selector(toggleItalic(_:))),
            .init(title: "Toggle Inline Code", detail: "Wrap text in backticks", shortcut: "⌥⌘C", action: #selector(toggleInlineCode(_:))),
            .init(title: "Toggle Strikethrough", detail: "Wrap text in double tildes", shortcut: "⇧⌘X", action: #selector(toggleStrike(_:))),
            .init(title: "Insert Link", detail: "Use selected text as a label or URL", shortcut: "⌘K", action: #selector(insertMarkdownLink(_:))),
            .init(title: "Toggle Document Outline", detail: "Document navigation", shortcut: "⌥⌘O", action: #selector(toggleOutline(_:))),
            .init(title: "Go to Heading…", detail: "Document navigation", shortcut: "⌘R", action: #selector(goToHeading(_:))),
            .init(title: "Go to Line…", detail: "Document navigation", shortcut: "⌃G", action: #selector(goToLine(_:))),
            .init(title: "Back", detail: "Document navigation", shortcut: "⌃−", action: #selector(navigateBack(_:))),
            .init(title: "Forward", detail: "Document navigation", shortcut: "⌃⇧−", action: #selector(navigateForward(_:))),
            .init(title: "Writing Settings…", detail: "Font, size, column width and line spacing", shortcut: "⌘,", action: #selector(showWritingSettings(_:))),
            .init(title: writingLayout ? "Use Full-Width Layout" : "Use Writing Layout", detail: "Toggle centered prose and full-width monospaced source", shortcut: "", action: #selector(toggleWritingLayout(_:))),
            .init(title: distractionFree ? "Exit Distraction-Free Mode" : "Enter Distraction-Free Mode", detail: "Hide the workspace while writing", shortcut: "⇧⌘D", action: #selector(toggleDistractionFree(_:))),
            .init(title: paragraphFocus ? "Disable Paragraph Focus" : "Enable Paragraph Focus", detail: "Dim surrounding paragraphs", shortcut: "⌥⌘P", action: #selector(toggleParagraphFocus(_:))),
            .init(title: typewriterScrolling ? "Disable Typewriter Scrolling" : "Enable Typewriter Scrolling", detail: "Center the current source line", shortcut: "⌥⌘T", action: #selector(toggleTypewriter(_:))),
            .init(title: sidebarVisible ? "Hide Sidebar" : "Show Sidebar", detail: "Toggle the workspace file explorer", shortcut: "⌥⌘S", action: #selector(toggleSidebar(_:))),
            .init(title: readerVisible ? "Hide Markdown Reader" : "Show Markdown Reader", detail: "Toggle rendered Markdown beside the source", shortcut: "⌘\\", action: #selector(toggleReader(_:))),
            .init(title: "Cycle View Mode (Source / Split / Reader)", detail: "Switch between source, split, and reader-only layouts", shortcut: "⇧⌘R", action: #selector(cycleViewMode(_:))),
            .init(title: syncScrollEnabled ? "Disable Sync Scroll" : "Enable Sync Scroll", detail: "Keep source editor and reader aligned while scrolling", shortcut: "", action: #selector(toggleSyncScroll(_:))),
            .init(title: "Refresh Explorer", detail: "Refresh folder entries without reloading documents", shortcut: "", action: #selector(refreshFolder(_:))),
            .init(title: "Reveal Recovery Folder", detail: "Locate the active document’s recorded recovery directory", shortcut: "", action: #selector(revealRecoveryFolder(_:))),
            .init(title: "Find in Document", detail: "Search the active editor with the native find bar", shortcut: "⌘F", action: #selector(findDocument(_:)))
        ]
    }
    func commandItems() -> [NavigationItem] {
        paletteCommands.map { command in
            let enabled = validateMenuItem(NSMenuItem(title: command.title, action: command.action, keyEquivalent: ""))
            return NavigationItem(id: NSStringFromSelector(command.action), title: command.title,
                                  detail: enabled ? command.detail : "Unavailable now · " + command.detail,
                                  shortcut: command.shortcut, enabled: enabled)
        }
    }
    @objc func commandPalette(_ sender: Any?) {
        guard canStartOperation else { return }
        let items = commandItems()
        showPalette(title: "Commands", placeholder: "Type a command…", items: items,
                    status: "Commands respect the same rules as menus.") { [weak self] id in
            guard let self, let command = paletteCommands.first(where: { NSStringFromSelector($0.action) == id }),
                  validateMenuItem(NSMenuItem(title: command.title, action: command.action, keyEquivalent: "")) else { return }
            perform(command.action, with: nil)
        }
    }
    private func openDocumentItems() -> [NavigationItem] {
        documents.filter { $0.session.canEdit }.map {
            NavigationItem(id: "tab:" + $0.id.uuidString, title: $0.displayName,
                           detail: $0.url?.path ?? "Untitled document", shortcut: $0.session.isDirty ? "● Open" : "Open",
                           isOpenDocument: true)
        }
    }
    @objc func quickOpen(_ sender: Any?) {
        guard canStartOperation else { return }
        let root = browser.rootURL
        let palette = showPalette(title: "Quick Open", placeholder: "Search Markdown files by name or path…",
                                  items: openDocumentItems(),
                                  status: root == nil ? "Open a folder to search beyond your tabs." : "Searching workspace…") { [weak self] id in
            guard let self else { return }
            if id.hasPrefix("tab:"), let document = documents.first(where: { "tab:" + $0.id.uuidString == id }) {
                select(document)
            } else if id.hasPrefix("file:"), let url = URL(string: String(id.dropFirst(5))) { openURL(url) }
        }
        guard let root, let palette else { return }
        Task {
            // Cancellation is logical. Keep a blocked enumerator's slot until it returns.
            if let previous = scanWorker {
                palette.update(openDocumentItems(), status: "Waiting for the previous folder scan to finish; open tabs remain searchable.")
                _ = await previous.value
            }
            guard navigationPalette === palette else { return }
            let token = UUID()
            let scan = scanFiles
            let worker = Task.detached(priority: .userInitiated) { scan(root) }
            scanToken = token; scanWorker = worker
            let result = await worker.value
            if scanToken == token { scanWorker = nil; scanToken = nil }
            guard navigationPalette === palette else { return }
            let openPaths = Set(documents.compactMap { $0.url.map { TextFileCreator.canonicalDestination($0).path } })
            let files = result.files.filter { !openPaths.contains(TextFileCreator.canonicalDestination($0.url).path) }.map {
                NavigationItem(id: "file:" + $0.url.absoluteString, title: $0.url.lastPathComponent, detail: $0.relativePath)
            }
            var status = "\(result.files.count) Markdown files · \(root.lastPathComponent)"
            if result.truncated { status += " · Partial scan (limit reached or cancelled)" }
            if result.unreadableDirectories > 0 { status += " · \(result.unreadableDirectories) unreadable entries" }
            palette.update(openDocumentItems() + files, status: status)
        }
    }
    @discardableResult
    private func showPalette(title: String, placeholder: String, items: [NavigationItem], status: String,
                             choose: @escaping (String) -> Void) -> NavigationPalette? {
        guard let window else { return nil }
        let palette = NavigationPalette(title: title, placeholder: placeholder)
        navigationPalette = palette
        transitionActive = true; updateUI()
        palette.update(items, status: status)
        palette.onFinish = { [weak self, weak palette] id in
            guard let self, let palette, navigationPalette === palette else { return }
            scanWorker?.cancel()
            navigationPalette = nil
            transitionActive = false; updateUI()
            window.makeFirstResponder(textView)
            if let id { choose(id) }
        }
        palette.present(on: window)
        return palette
    }
    @objc func findDocument(_ sender: Any?) {
        guard !transitionActive, let active, active.session.canEdit else { return }
        window?.makeFirstResponder(active.textView)
        let item = NSMenuItem()
        item.tag = (sender as? NSMenuItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
        active.textView.performFindPanelAction(item)
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(commandPalette(_:)), #selector(quickOpen(_:)): return canStartOperation
        case #selector(findDocument(_:)): return !transitionActive && session.canEdit
        case #selector(closeDocument(_:)): return active != nil && !busy && !transitionActive
        case #selector(refreshFolder(_:)): return canStartOperation && browser.rootURL != nil
        case #selector(openFolder(_:)), #selector(openDocument(_:)), #selector(newDocument(_:)): return canStartOperation
        case #selector(saveAsDocument(_:)): return canStartOperation && session.canSaveAs
        case #selector(reloadDocument(_:)): return canStartOperation && session.file != nil
        case #selector(revealRecoveryFolder(_:)): return canStartOperation && session.recoveryDirectory != nil
        case #selector(cancelRead(_:)): return !transitionActive && readDocument?.session.isLoading == true
        case #selector(toggleBold(_:)), #selector(toggleItalic(_:)), #selector(toggleInlineCode(_:)),
             #selector(toggleStrike(_:)), #selector(insertMarkdownLink(_:)): return canFormat
        case #selector(showWritingSettings(_:)): return canStartOperation && active?.textView.hasMarkedText() != true
        case #selector(toggleWritingLayout(_:)):
            menuItem.state = writingLayout ? .on : .off
            return !transitionActive && active?.textView.hasMarkedText() != true
        case #selector(toggleDistractionFree(_:)):
            menuItem.state = distractionFree ? .on : .off
            return !transitionActive && (distractionFree || (!busy && session.canEdit)) && active?.textView.hasMarkedText() != true
        case #selector(toggleParagraphFocus(_:)), #selector(toggleTypewriter(_:)):
            let checked = menuItem.action == #selector(toggleParagraphFocus(_:)) ? paragraphFocus : typewriterScrolling
            menuItem.state = checked ? .on : .off
            return !transitionActive && viewMode != .reader && session.canEdit
        case #selector(toggleOutline(_:)):
            menuItem.state = outlinePanel.view.isHidden ? .off : .on
            return !transitionActive && !distractionFree
        case #selector(goToHeading(_:)): return canJump && !distractionFree
        case #selector(goToLine(_:)): return canJump && statsIndex != nil
        case #selector(navigateBack(_:)): return canJump && !past.isEmpty
        case #selector(navigateForward(_:)): return canJump && !future.isEmpty
        case #selector(toggleSidebar(_:)): return !transitionActive && !distractionFree
        case #selector(toggleReader(_:)), #selector(cycleViewMode(_:)): return !transitionActive
        case #selector(showSourceOnly(_:)): menuItem.state = viewMode == .source ? .on : .off; return !transitionActive
        case #selector(showSplitView(_:)): menuItem.state = viewMode == .split ? .on : .off; return !transitionActive
        case #selector(showReaderOnly(_:)): menuItem.state = viewMode == .reader ? .on : .off; return !transitionActive
        case #selector(toggleSyncScroll(_:)): menuItem.state = syncScrollEnabled ? .on : .off; return !transitionActive
        case #selector(saveDocument(_:)): return session.canInvokeSave && !transitionActive && !busy
        case #selector(undoDocument(_:)): return editorUndoManager.canUndo && !transitionActive
        case #selector(redoDocument(_:)): return editorUndoManager.canRedo && !transitionActive
        default: return true
        }
    }
}

extension EditorWindowController {
    private var canJump: Bool {
        canStartOperation && active?.session.canEdit == true && active?.textView.hasMarkedText() == false
    }

    private func setOutline(_ visible: Bool) {
        guard outlinePanel.view.isHidden == visible else { return }
        if !visible { outlineWidth = outlinePanel.view.frame.width }
        outlinePanel.view.isHidden = !visible
        workspaceSplit.adjustSubviews()
        if visible {
            workspaceSplit.setPosition(workspaceSplit.bounds.width - outlineWidth, ofDividerAt: 1)
        }
        updateOutline()
    }

    @objc func toggleOutline(_ sender: Any?) {
        guard !transitionActive, !distractionFree else { return }
        setOutline(outlinePanel.view.isHidden)
    }

    @objc func goToHeading(_ sender: Any?) {
        guard canJump, !distractionFree else { return }
        setOutline(true)
        outlinePanel.mode.selectedSegment = 0
        outlinePanel.changeMode()
        window?.makeFirstResponder(outlinePanel.search)
        outlinePanel.search.selectText(nil)
    }

    private func updateOutline() {
        guard !outlinePanel.view.isHidden, let active, let key = statsKey else {
            outlineTask?.cancel()
            selectionTask?.cancel()
            if outlineKey != nil { outlinePanel.set(nil, for: nil) }
            outlineKey = nil
            return
        }
        if outlineKey != key {
            outlineKey = key
            outlineTask?.cancel()
            outlinePanel.set(nil, for: active)
            let source = active.session.text
            outlineTask = Task { [weak self, outlineWorker] in
                do {
                    try await Task.sleep(for: .milliseconds(160))
                    let model = try await outlineWorker.analyze(source)
                    guard let self, !Task.isCancelled, outlineKey == key else { return }
                    outlinePanel.set(model, for: self.active)
                    followPosition()
                } catch { return }
            }
        }
        followPosition()
        updateSelectionReport()
    }

    private func followPosition() {
        if let place { outlinePanel.follow(place.line) }
    }

    @objc private func readerSelectionChanged() {
        if readerVisible { updateSelectionReport() }
    }

    private func updateSelectionReport() {
        selectionTask?.cancel()
        guard !outlinePanel.view.isHidden, outlinePanel.showsStats, let active else { return }
        let view = viewMode == .reader || (readerVisible && window?.firstResponder === reader.textView)
            ? reader.textView : active.textView
        let range = view.selectedRange()
        outlinePanel.selection = ""
        guard range.length > 0 else { return }
        selectionTask = Task { [weak self, weak view, outlineWorker] in
            do {
                try await Task.sleep(for: .milliseconds(130))
                guard let view, view.selectedRange() == range, let storage = view.textStorage,
                      NSMaxRange(range) <= storage.length else { return }
                let source = storage.attributedSubstring(from: range).string
                let result = try await outlineWorker.analyze(source)
                guard !Task.isCancelled else { return }
                self?.outlinePanel.selection = "\n\nSELECTION\n\n" + result.summary
            } catch { return }
        }
    }

    private var place: Place? {
        guard let active, active.session.canEdit else { return nil }
        if viewMode == .reader, let line = reader.topSourceLine() {
            return Place(id: active.id, line: Int(line), offset: 0)
        }
        let location = active.textView.selectedRange().location
        let line = statsIndex?.lineIndex(at: location) ?? 0
        return Place(id: active.id, line: line, offset: location - (statsIndex?.start(ofLine: line) ?? 0))
    }

    private func remember() {
        guard let place else { return }
        if past.last != place { past.append(place) }
        if past.count > 100 { past.removeFirst() }
        future.removeAll()
    }

    func jump(to line: Int) {
        guard canJump, let active, let statsIndex, (0..<statsIndex.lineCount).contains(line) else { return }
        if place?.line != line || place?.offset != 0 { remember() }
        move(to: Place(id: active.id, line: line, offset: 0), index: statsIndex)
    }

    private func move(to target: Place, index: WritingStats.Index) {
        guard let active else { return }
        let view = active.textView
        let line = min(target.line, index.lineCount - 1)
        let source = view.string as NSString
        var location = min(source.length, index.start(ofLine: line) + target.offset)
        if location < source.length { location = source.rangeOfComposedCharacterSequence(at: location).location }
        let range = NSRange(location: location, length: 0)
        view.setSelectedRange(range)
        if viewMode != .reader { view.scrollRangeToVisible(range) }
        if readerVisible { reader.navigate(to: line) }
        outlinePanel.follow(line)
        window?.makeFirstResponder(viewMode == .reader ? reader.textView : view)
    }

    @objc func navigateBack(_ sender: Any?) { traverse(back: true) }
    @objc func navigateForward(_ sender: Any?) { traverse(back: false) }

    private func traverse(back: Bool) {
        guard canJump, let here = place, let target = back ? past.last : future.last,
              let doc = documents.first(where: { $0.id == target.id }), doc.session.canEdit else { return }
        if back { past.removeLast(); future.append(here) }
        else { future.removeLast(); past.append(here) }
        restoringPlace = true
        defer { restoringPlace = false }
        if active !== doc { select(doc) }
        move(to: target, index: statsIndex ?? WritingStats.Index(doc.session.text))
    }

    @objc func goToLine(_ sender: Any?) {
        guard canJump, let window, let statsIndex else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Line"
        alert.informativeText = "Enter a line from 1 to \(statsIndex.lineCount)."
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        input.stringValue = String((place?.line ?? 0) + 1)
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        transitionActive = true
        updateUI()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.transitionActive = false
            self.updateUI()
            guard response == .alertFirstButtonReturn else { return }
            guard let number = Int(input.stringValue), (1...statsIndex.lineCount).contains(number) else {
                NSSound.beep()
                self.goToLine(nil)
                return
            }
            self.jump(to: number - 1)
        }
    }
}
