# Vavrio

Vavrio is a native macOS Markdown workspace built with Swift and AppKit.
Create or open Markdown files in tabs, edit independently, and read common Markdown alongside the source.

## Usage

### Document navigation and statistics

Use Navigate → Toggle Document Outline (⌥⌘O) to resize or hide the right panel. ⌘R focuses the heading filter. Click a result or press Return for the first match. The outline uses Reader’s H1–H6 syntax, including unsaved edits. Folded headings are remembered per open tab by level, title and occurrence. Filtering includes hidden descendants. Counts include each heading and its subsections.

Control-G jumps to a one-based line. Control-minus and Control-Shift-minus move back and forward across jumps and open tabs. History keeps up to 100 locations in memory. Edits can shift saved line positions. Reader positions are approximate and subject to its preview limit.

Choose Statistics for the full document and current selection. Word and sentence counts use Foundation segmentation on Markdown prose, including heading titles, link labels and table cells. Inline code, fenced code and link destinations are excluded. List items and quote blocks count as paragraphs. Characters count source graphemes with and without whitespace. Selections are analyzed as independent snippets, so partial markup or rendered Reader selections can differ from source. Estimates use 220 words/min reading and 140 speaking. The compact status bar retains its whitespace-based source count and 200 words/min estimate. Analysis runs off the main thread while the panel is open. Large files may take longer to update.

### Workspace commands

- Quick Open: ⌘P. Search open tabs and Markdown filenames/paths under the current folder; use arrows and Return to select, Escape to cancel.
- Command Palette: ⇧⌘P. Search workspace commands, with shortcuts and availability shown. Commands use the same save/recovery gates as menus. New queries select the highest-ranked available result; background updates preserve your selection. Return/Escape also work after clicking the result list.
- Find: ⌘F. Open the native editor find bar; ⌘G / ⇧⌘G find next/previous.
- Open Folder: ⇧⌘O. Expand folders and select `.md` or `.markdown` files. Drag the sidebar divider to resize it. Long names shorten in the middle and hovering shows the full path. Hiding and showing the sidebar restores its width within the window.
- Open File: ⌘O. Reopening the same path selects its existing tab.
- New: ⌘N. Creates an editable untitled Markdown tab without writing to disk.
- Save: ⌘S. Saves the active document explicitly; untitled documents first ask for a new destination. An empty untitled document can be saved deliberately, or closed without prompting.
- Save As: ⇧⌘S. Creates a new `.md` file and follows it in the same tab, preserving undo history, selection, and scrolling. The original file is untouched. Existing destinations are never replaced, including files created by another process during the operation.
- Undo/Redo: ⌘Z / ⇧⌘Z. Each document retains its own history.
- Close Tab: × or ⌘W. Dirty documents offer Save/Discard/Cancel.
- Refresh reloads the explorer listing without rereading or closing documents; it is disabled until a folder is open.
- File → Reload from Disk rereads the active document. Dirty or uncertain documents require confirmation; Cancel is the default. Copy wanted edits first. Successful reload replaces text, clears undo/redo, and resets selection and scrolling to the start.
- File → Reveal Recovery Folder reveals the latest recorded recovery or cleanup directory for the active document when no operation or dialog is pending. A missing directory produces an error; it is never recreated or deleted.
- Reader toggles the rendered pane and follows unsaved edits.
- View → Writing Layout is on by default. Source and Reader use a centered column on wide screens and smaller margins in narrow panes. Source keeps Markdown punctuation visible and uses proportional prose, hanging list indents and monospaced code. Turn Writing Layout off for full-width panes and monospaced source. The Command Palette also offers this switch. The layout is shared across tabs and remembered on launch.
- Vavrio → Writing Settings… (⌘,) previews the installed prose font, text size, writing width and line spacing. Apply saves these settings locally. Restore Defaults changes the preview until you apply it. Missing fonts fall back to the system font. Full-width Source stays monospaced, and the reader keeps separate styles for tables and code.
- Toggle the sidebar with ⌥⌘S. The status bar shows whitespace-delimited source words (including standalone Markdown markers), estimated reading time at 200 words per minute, cursor line and UTF-16 column, and line ending. Counts above 8 KiB refresh after a 120 ms typing pause on a background worker. During that pause the previous count can remain visible.

### Focus controls

These three View menu commands are independent, available in the Command Palette and reset on launch.

- Distraction-Free Mode (⇧⌘D) temporarily switches to Source and hides the sidebar, tabs, toolbar and ordinary status bar. The status bar reappears for file operations, read errors, unavailable saves and recovery information. Press ⇧⌘D again or Escape in the editor to restore the previous workspace. Choosing Split or Reader also leaves this mode.
- Paragraph Focus (⌥⌘P) dims the source around the current paragraph or selection. Wrapped lines stay together. Each source paragraph ends at a paragraph separator, including a newline.
- Typewriter Scrolling (⌥⌘T) adds vertical space so the insertion line can stay near the center of the source pane, including at the beginning and end. Manual scrolling remains available until you move the caret or edit.

### Markdown editing

- Use Format or the Command Palette for bold (⌘B), italic (⌘I), inline code (⌥⌘C), strikethrough (⇧⌘X) and links (⌘K). Wrap a single-line selection or insert paired markers at the caret. Select a label to fill in its link destination, or select an HTTP(S) URL to fill in its label.
- Return continues basic unordered lists, numbered lists, task lists and quotes. The next task is unchecked. Return on an empty marker exits the item or removes one quote level. Continuations use the local line ending where available.
- Tab and ⇧Tab indent or outdent a list line or selected lines by two spaces. Outdent also accepts a leading tab. Each Markdown command uses the native undo manager.
- The helpers operate on one source selection. They leave fenced code, marked text during input composition and Reader alone. They recognize common line prefixes and simple delimiters, without full Markdown context or renumbering subsequent items.

Switching tabs retains text, selection, scrolling and undo history. Closing a tab does not delete its file.
The explorer omits hidden entries and symlinks. Folder changes leave existing tabs open.

Quick Open scans on demand without reading file contents or watching the filesystem. It skips hidden entries, symbolic links, and package descendants. Each scan is bounded to 10,000 visited entries, 2,000 Markdown files, and a cooperative two-second time budget, with up to 100 ranked results displayed. Exact/prefix filename matches lead path and fuzzy subsequence matches; open tabs are prioritized. Partial scans and unreadable entries are reported. Cancellation does not interrupt a stalled filesystem call, and only one scan worker is retained at a time. Reopen Quick Open to rescan. These bounds are resource policies, not measured latency guarantees.

Navigation sheets are unavailable during document operations or another modal transition. While a navigation sheet is open, editor changes and conflicting commands are blocked. Native Find remains available in editable documents during reads and saves, consistent with existing edit-during-operation behavior.

## Build and run

The package declares macOS 14 and Swift 6. Reference-machine checks used an Apple M1 Mac with 8 GB memory;
macOS 14 compatibility and a resource advantage have not been established.
No third-party dependencies are required.

```sh
sh Scripts/build.sh
./.build/debug/Vavrio
```

The reference toolchain has incompatible SwiftPM manifest interfaces. Use the existing local workaround:

```sh
sh Scripts/build.sh --local-manifest-libs
./.build/debug/Vavrio
```

This copies installed manifest libraries under ignored `.build`, omitting private interfaces.
It does not download software or modify the installed toolchain. Builds use two jobs.

## Tests and packaging

```sh
SWIFTPM_CUSTOM_LIBS_DIR="$PWD/.build/swiftpm-local-libs" xcrun swift test --jobs 2 --disable-xctest
sh Scripts/package-app.sh --local-manifest-libs
git diff --check
```

On a healthy toolchain, omit the environment override and packaging workaround flag.
Packaging produces a fresh ad-hoc-signed development bundle under `.build/app-packages`.
It does not install or launch the app. About Vavrio shows version, local build number, UTC build date and Git revision with a copy button. Packaging reserves numbers starting at 12 under .build/build-numbers. Deleting that folder resets the local sequence. A dirty suffix indicates uncommitted changes.

Run `/usr/bin/python3 Scripts/refresh-app.py "<packaged app path>"` to verify the package and existing Applications copy. Only after explicit authorization and a confirmed manual quit, append `--install-after-confirmed-quit`. The script checks the process, app identity and signatures, stages a verified copy, exchanges it atomically on the same volume and checks both bundles against their original file hashes. The old app remains in the printed .build/app-backups folder. Preserve this directory when cleaning build output.
This is not a notarized public distribution or automatic updater.

## File behavior and limitations

Supported input is a regular UTF-8 file up to **2 MiB (2,097,152 bytes, including any byte-order mark)**. At most one initial UTF-8 BOM is omitted from display and retained for saving; subsequent U+FEFF characters remain text. Existing line endings are retained; newly entered text follows the native text editor's insertion behavior without whole-file newline normalization. Invalid UTF-8 and NUL-containing data are rejected. Symlinks to regular files remain viewable, while special files and folders are rejected. The limit is provisional; near-limit/long-line layout performance remains unmeasured.

Saving initially supports existing local, current-user-owned, single-link regular files with owner read/write permission. It refuses selected symlinks, special permission bits, extended ACLs on the file, unsupported ACLs on the immediate parent, unsupported flags, resource-fork/compression metadata, and unavailable or excessive xattrs (256 KiB bound). Ordinary/executable modes, ownership, exact creation time, supported flags, and supported xattrs are checked before/after replacement. An unsupported file can still be viewed and edited for Save As to a new file or copying elsewhere; its Save control is disabled with a reason.

The writer compares target identity, complete original bytes, metadata, and parent identity against the opened snapshot. It verifies an original copy in private same-volume staging, modifies only staged bytes, rechecks the target, then replaces and verifies the result. Detected external changes refuse Save and retain edits. File coordination and checks cannot prevent an uncooperative process from changing the file between the final check and replacement. There is no atomic compare-and-swap or power-loss durability guarantee. An uncertain outcome keeps edits/recovery information and blocks retry until a successful Reload from Disk; no automatic rollback or force overwrite occurs.

Document filesystem work runs off the main actor, with one outstanding document operation across the workspace. During Open or Reload, loaded tabs remain selectable and editable, including undo/redo and copying. New documents, opens, reloads, saves, folder changes/Refresh, tab/window closing, and quitting remain blocked until the reader returns. Saves retain their existing restrictions on tab switching; edits during a save remain dirty if they differ from its saved snapshot. Confirmation and error sheets block switching and editing.

Cancel Read targets the outstanding read even after switching tabs. Cancellation and a logical 10-second timeout reject late results while retaining the worker slot until synchronous I/O returns; neither interrupts a stalled filesystem call. Failed, cancelled, timed-out, or superseded reloads retain the current text, baseline, undo history, and view state. Any edit or undo/redo during a reload prevents adoption, even if the text returns to its earlier value. Background completion does not select its tab.

The app does not watch for external changes. Opening an already-open path selects its tab; use File → Reload from Disk to refresh its contents. Conflict refusals leave edits intact without replacement. Uncertain saves may already have changed disk contents and block Save; copy wanted edits before reloading. The latest returned recovery/cleanup directory remains available across reloads and later saves until the tab closes or another directory replaces it. A directory is not a guarantee of a complete backup, and Vavrio never automatically restores or deletes it.


New and Save As use a separate creation writer: private same-volume staging, verified UTF-8 bytes, and exclusive publication to a previously absent destination. Files receive current-user ownership and owner-only read/write permissions (`0600`). Source timestamps, executable bits, tags, and extended attributes are not copied. System-created metadata, including macOS provenance when present, is inspected and verified unchanged across publication. Local storage, an existing supported parent directory, and a supported parent ACL are required. For creation and replacement, the only accepted extended parent rules are non-inherited, non-inheriting everyone denials of delete or writeextattr on the directory itself, as seen on macOS Desktop. These rules are checked for changes and never modified. Files and private staging directories still require no extended ACL. Unsupported parent protection settings are refused. Existing BOM policy is retained; new untitled documents use UTF-8 without a BOM. The same 2 MiB and encoding restrictions apply.

Save As is available for clean, dirty, save-ineligible, conflicted, and uncertain documents. The current path and paths associated with other open tabs are refused even if absent. Successful creation adopts a fresh baseline; edits made during writing remain unsaved. A definite failure preserves the existing association and editor state. A post-publication verification failure records the attempted path, keeps the original association (or untitled state), and blocks ordinary Save. Save As can preserve the text at a different new path; reuse of the recorded uncertain destination is refused until that uncertainty is resolved. Reload remains tied to the original associated file and is unavailable for untitled documents. No automatic rollback, destination deletion, or power-loss durability guarantee is provided.

Dirty untitled documents offer Save/Discard/Cancel on close or quit. Save-ineligible or uncertain documents offer Save As instead. Cancelling the destination panel or encountering a failed/uncertain creation keeps the document open. The document lifecycle remains explicit in DocumentSession; NSDocument migration is deferred until broader features such as autosave or restoration are considered.

Source syntax highlighting covers the first 120,000 UTF-16 units. Ordinary small edits in fully highlighted, fence-free documents restyle the affected lines. Larger changes and documents with code fences can require another pass over the highlighted range, which still runs on the main thread. Styling is a visual aid and does not implement a full Markdown grammar.

The reader supports headings, emphasis, inline code, syntax-highlighted fenced code blocks (with language labels), ordered and nested lists, task lists, nested blockquotes, aligned native tables, thematic breaks, and HTTP(S) links.
Images and relative-link navigation are unsupported.
Parsing and syntax tokenization run off the main actor, debounced by 150 ms and limited to 200,000 characters; the source remains complete.
Use the Source / Split / Reader control, `⌘\` (Toggle Reader), or `⇧⌘R` (Cycle View Mode) to switch layouts; View → Sync Scroll keeps the editor and reader aligned in Split view.
Autosave, file management and tab restoration are not implemented.

## Architecture

- AppDelegate owns application startup, menus and termination delegation.
- EditorWindowController owns the workspace window, commands and close/quit decisions.
- EditorDocument retains each native editor, scroll view and undo manager.
- DocumentSession owns text, baseline and asynchronous operation state.
- Foundation/Darwin storage code owns encoding, eligibility and persistence independently of AppKit.
- MarkdownBrowser and MarkdownReader own their respective native UI behavior.

The longer-term direction is a native IDE with an independently reusable AI-agent runtime.
That runtime is not implemented; it must remain independent of AppKit and usable by a CLI without an always-running service.

Contributor instructions are in [AGENTS.md](AGENTS.md). Icon provenance remains in [Assets](Assets/README.md).
The retained replacement probe is an investigation with useful future Save As evidence, not production storage code.

## License

A project license has not yet been selected.

The workspace recovery native acceptance checklist is in [Tests/NativeWorkspaceRecovery.md](Tests/NativeWorkspaceRecovery.md). Automated AppKit tests do not establish visible native behavior or performance.
