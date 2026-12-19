import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let editor = EditorWindowController(preferenceStore: .standard)
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleOpenDocuments(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenu()
        editor.showWindow(nil)
        NSApplication.shared.activate()
    }
    @objc private func handleOpenDocuments(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let direct = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return }
        var urls: [URL] = []
        if direct.numberOfItems > 0 {
            for index in 1...direct.numberOfItems {
                if let url = direct.atIndex(index)?.fileURLValue { urls.append(url) }
            }
        } else if let url = direct.fileURLValue {
            urls.append(url)
        }
        guard !urls.isEmpty else { return }
        editor.openExternalURLs(urls)
        editor.showWindow(nil)
        NSApplication.shared.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func application(_ sender: NSApplication, open urls: [URL]) {
        editor.openExternalURLs(urls)
        editor.showWindow(nil)
        sender.activate()
    }
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let accepted = editor.openExternalURLs(filenames.map { URL(fileURLWithPath: $0) })
        editor.showWindow(nil)
        sender.activate()
        sender.reply(toOpenOrPrint: accepted ? .success : .failure)
    }
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let accepted = editor.openExternalURLs([URL(fileURLWithPath: filename)])
        editor.showWindow(nil)
        sender.activate()
        return accepted
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        editor.requestApplicationTermination { sender.reply(toApplicationShouldTerminate: $0) }
    }
    @objc private func about(_ sender: Any?) {
        let info = Bundle.main.infoDictionary ?? [:]
        func value(_ key: String) -> String { info[key] as? String ?? "unpackaged" }
        let details = """
        Version \(value("CFBundleShortVersionString")) · Build \(value("CFBundleVersion"))
        Built \(value("VavrioBuildDate"))
        Git \(value("VavrioCommit"))
        """
        let alert = NSAlert()
        alert.messageText = "Vavrio"
        alert.informativeText = details
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy Build Info")
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("Vavrio " + details, forType: .string)
        }
    }

    func configureMenu() {
        let menuBar = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "Vavrio")
        applicationMenu.addItem(withTitle: "About Vavrio", action: #selector(about(_:)), keyEquivalent: "").target = self
        applicationMenu.addItem(.separator())
        let settings = applicationMenu.addItem(withTitle: "Writing Settings…", action: #selector(EditorWindowController.showWritingSettings(_:)), keyEquivalent: ",")
        settings.target = editor
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "Quit Vavrio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu; menuBar.addItem(applicationItem)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let new = fileMenu.addItem(withTitle: "New", action: #selector(EditorWindowController.newDocument(_:)), keyEquivalent: "n")
        new.target = editor
        let openItem = fileMenu.addItem(withTitle: "Open…", action: #selector(EditorWindowController.openDocument(_:)), keyEquivalent: "o")
        openItem.target = editor
        let saveItem = fileMenu.addItem(withTitle: "Save", action: #selector(EditorWindowController.saveDocument(_:)), keyEquivalent: "s")
        saveItem.target = editor
        let saveAs = fileMenu.addItem(withTitle: "Save As…", action: #selector(EditorWindowController.saveAsDocument(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        saveAs.target = editor
        let reload = fileMenu.addItem(withTitle: "Reload from Disk", action: #selector(EditorWindowController.reloadDocument(_:)), keyEquivalent: "")
        reload.target = editor
        let recovery = fileMenu.addItem(withTitle: "Reveal Recovery Folder", action: #selector(EditorWindowController.revealRecoveryFolder(_:)), keyEquivalent: "")
        recovery.target = editor
        fileMenu.addItem(.separator())
        let close = fileMenu.addItem(withTitle: "Close Tab", action: #selector(EditorWindowController.closeDocument(_:)), keyEquivalent: "w")
        close.target = editor
        let folder = fileMenu.addItem(withTitle: "Open Folder…", action: #selector(EditorWindowController.openFolder(_:)), keyEquivalent: "o")
        folder.keyEquivalentModifierMask = [.command, .shift]; folder.target = editor
        fileItem.submenu = fileMenu; menuBar.addItem(fileItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        let undo = editMenu.addItem(withTitle: "Undo", action: #selector(EditorWindowController.undoDocument(_:)), keyEquivalent: "z")
        undo.target = editor
        let redo = editMenu.addItem(withTitle: "Redo", action: #selector(EditorWindowController.redoDocument(_:)), keyEquivalent: "z")
        redo.target = editor; redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        for (title, key, modifiers, action) in [
            ("Find…", "f", NSEvent.ModifierFlags.command, NSTextFinder.Action.showFindInterface),
            ("Find Next", "g", NSEvent.ModifierFlags.command, NSTextFinder.Action.nextMatch),
            ("Find Previous", "g", NSEvent.ModifierFlags([.command, .shift]), NSTextFinder.Action.previousMatch)
        ] {
            let item = editMenu.addItem(withTitle: title, action: #selector(EditorWindowController.findDocument(_:)), keyEquivalent: key)
            item.target = editor; item.tag = action.rawValue; item.keyEquivalentModifierMask = modifiers
        }
        editItem.submenu = editMenu; menuBar.addItem(editItem)
        let format = NSMenu(title: "Format")
        for (title, key, flags, action) in [
            ("Bold", "b", NSEvent.ModifierFlags.command, #selector(EditorWindowController.toggleBold(_:))),
            ("Italic", "i", .command, #selector(EditorWindowController.toggleItalic(_:))),
            ("Inline Code", "c", [.command, .option], #selector(EditorWindowController.toggleInlineCode(_:))),
            ("Strikethrough", "x", [.command, .shift], #selector(EditorWindowController.toggleStrike(_:))),
            ("Insert Link", "k", .command, #selector(EditorWindowController.insertMarkdownLink(_:)))
        ] {
            let item = format.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = editor
        }
        let formatItem = NSMenuItem()
        formatItem.submenu = format
        menuBar.addItem(formatItem)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let sourceOnly = viewMenu.addItem(withTitle: "Source Only", action: #selector(EditorWindowController.showSourceOnly(_:)), keyEquivalent: "")
        sourceOnly.target = editor
        let splitView = viewMenu.addItem(withTitle: "Split View", action: #selector(EditorWindowController.showSplitView(_:)), keyEquivalent: "")
        splitView.target = editor
        let readerOnly = viewMenu.addItem(withTitle: "Reader Only", action: #selector(EditorWindowController.showReaderOnly(_:)), keyEquivalent: "")
        readerOnly.target = editor
        viewMenu.addItem(.separator())
        let toggleReader = viewMenu.addItem(withTitle: "Toggle Reader", action: #selector(EditorWindowController.toggleReader(_:)), keyEquivalent: "\\")
        toggleReader.target = editor
        let writingLayout = viewMenu.addItem(withTitle: "Writing Layout", action: #selector(EditorWindowController.toggleWritingLayout(_:)), keyEquivalent: "")
        writingLayout.target = editor
        let toggleSidebar = viewMenu.addItem(withTitle: "Toggle Sidebar", action: #selector(EditorWindowController.toggleSidebar(_:)), keyEquivalent: "s")
        toggleSidebar.keyEquivalentModifierMask = [.command, .option]
        toggleSidebar.target = editor
        let cycleMode = viewMenu.addItem(withTitle: "Cycle View Mode", action: #selector(EditorWindowController.cycleViewMode(_:)), keyEquivalent: "r")
        cycleMode.keyEquivalentModifierMask = [.command, .shift]
        cycleMode.target = editor
        viewMenu.addItem(.separator())
        for (title, key, flags, action) in [
            ("Distraction-Free Mode", "d", NSEvent.ModifierFlags([.command, .shift]), #selector(EditorWindowController.toggleDistractionFree(_:))),
            ("Paragraph Focus", "p", [.command, .option], #selector(EditorWindowController.toggleParagraphFocus(_:))),
            ("Typewriter Scrolling", "t", [.command, .option], #selector(EditorWindowController.toggleTypewriter(_:)))
        ] {
            let item = viewMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = editor
        }
        viewMenu.addItem(.separator())
        let syncScroll = viewMenu.addItem(withTitle: "Sync Scroll", action: #selector(EditorWindowController.toggleSyncScroll(_:)), keyEquivalent: "")
        syncScroll.target = editor
        viewItem.submenu = viewMenu; menuBar.addItem(viewItem)
        let navigateItem = NSMenuItem()
        let navigate = NSMenu(title: "Navigate")
        let quick = navigate.addItem(withTitle: "Quick Open…", action: #selector(EditorWindowController.quickOpen(_:)), keyEquivalent: "p")
        quick.target = editor
        let toggleOutlineItem = navigate.addItem(withTitle: "Toggle Document Outline", action: #selector(EditorWindowController.toggleOutline(_:)), keyEquivalent: "o")
        toggleOutlineItem.target = editor
        toggleOutlineItem.keyEquivalentModifierMask = [.option, .command]
        let goToHeadingItem = navigate.addItem(withTitle: "Go to Heading…", action: #selector(EditorWindowController.goToHeading(_:)), keyEquivalent: "r")
        goToHeadingItem.target = editor
        goToHeadingItem.keyEquivalentModifierMask = [.command]
        let goToLineItem = navigate.addItem(withTitle: "Go to Line…", action: #selector(EditorWindowController.goToLine(_:)), keyEquivalent: "g")
        goToLineItem.target = editor
        goToLineItem.keyEquivalentModifierMask = [.control]
        let navigateBackItem = navigate.addItem(withTitle: "Back", action: #selector(EditorWindowController.navigateBack(_:)), keyEquivalent: "-")
        navigateBackItem.target = editor
        navigateBackItem.keyEquivalentModifierMask = [.control]
        let navigateForwardItem = navigate.addItem(withTitle: "Forward", action: #selector(EditorWindowController.navigateForward(_:)), keyEquivalent: "-")
        navigateForwardItem.target = editor
        navigateForwardItem.keyEquivalentModifierMask = [.control, .shift]

        let commands = navigate.addItem(withTitle: "Command Palette…", action: #selector(EditorWindowController.commandPalette(_:)), keyEquivalent: "p")
        commands.target = editor; commands.keyEquivalentModifierMask = [.command, .shift]
        navigateItem.submenu = navigate; menuBar.addItem(navigateItem)
        NSApplication.shared.mainMenu = menuBar
    }
}
