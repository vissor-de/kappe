// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import QuickLookUI
import SwiftUI

/// The Library window (design/screens/Library-*.png): opens from the menu panel, a double-click on the
/// menu bar icon and ⌘L; remembers its frame; runs the keyboard, Quick Look and capture actions.
@MainActor
final class LibraryWindowController: NSObject, NSWindowDelegate {
    static let shared = LibraryWindowController()
    private static let autosaveName = "KappeLibrary"
    /// Whether `shared` exists yet, so quitting never creates it just to look for unsaved notes.
    private(set) static var created = false

    override init() {
        super.init()
        Self.created = true
    }

    let model = LibraryModel(store: AppServices.captureStore, cache: .shared,
                             folder: { Settings.shared.saveFolder }, leavingSoon: LibraryWindowController.rule())
    /// The Text view's notes (Phase 11).
    let notes = NotesModel(store: AppServices.captureStore)
    /// Saves the note being edited 500 ms after typing stops, and when leaving it.
    private(set) lazy var noteAutosave = NoteAutosave { id, body in await NoteService.shared.save(id, body: body) }
    /// The detail pane's Note field: saved 600 ms after typing stops, and flushed on leaving it, closing the
    /// Library and quitting.
    private(set) lazy var captureNoteAutosave = NoteAutosave(delay: .milliseconds(600)) { [weak self] id, note in
        await self?.model.setNote(id, note)
    }
    private var window: LibraryWindow?
    private var clock: Task<Void, Never>?

    var isVisible: Bool { window?.isVisible == true }
    var libraryWindow: NSWindow? { window }

    /// The cleanup's own rule; `kept` as last read (captures open in the editor, pinned, or with an edited note).
    private static func rule(now: Date = Date()) -> LeavingSoon {
        LeavingSoon(enabled: Settings.shared.cleanupEnabled, afterDays: Settings.shared.cleanupAfterDays, now: now,
                    kept: CleanupService.shared.kept)
    }

    // MARK: Window

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        model.startObserving()
        notes.startObserving()
        startClock()
        // The permission banner lives in the Library; the standalone window is for when it is closed.
        PermissionWindowController.shared.close()
        LibraryMenu.install()
        WindowPresenter.bringToFront(window, regularApp: true)
    }

    private func makeWindow() -> LibraryWindow {
        let window = LibraryWindow(
            contentRect: NSRect(origin: .zero, size: LibraryStyle.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier("library")
        window.title = "Library"
        // No toolbar (its glass bar would cover the header); the traffic lights sit in the sidebar's top row,
        // placed by WindowChrome.
        WindowChrome.configure(window)
        window.isReleasedWhenClosed = false
        window.contentMinSize = LibraryStyle.minimumSize
        window.delegate = self
        window.controller = self

        let host = ChromeHostingView(rootView: LibraryView(model: model, controller: self).environment(Settings.shared))
        host.sizingOptions = []
        host.onLayout = { [weak self] in self?.placeTrafficLights() }
        WindowChrome.install(host, in: window, size: LibraryStyle.windowSize)
        // A benchmark run (Paths.benchmarkRoot, Debug builds) leaves the saved frame alone.
        if Benchmark.isActive {
            window.center()
        } else {
            if !window.setFrameUsingName(Self.autosaveName) { window.center() }
            window.setFrameAutosaveName(Self.autosaveName)
        }
        placeTrafficLights(window)
        return window
    }

    /// Library-light.png: the traffic lights in the sidebar's top row, 18 pt sidebar padding plus 8 pt row
    /// padding in, 12 pt sidebar padding plus 8 pt from the left: first light 20 pt in, centres 24 pt down.
    static let trafficLights = WindowChrome.TrafficLights(inset: 12 + 8, centreY: LibraryStyle.sidebarTopPadding + 6)

    private func placeTrafficLights(_ target: NSWindow? = nil) {
        guard let window = target ?? window else { return }
        WindowChrome.place(Self.trafficLights, in: window)
    }

    func windowDidResize(_ notification: Notification) { placeTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { placeTrafficLights() }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
            LibraryMenu.remove()
            model.stopObserving()
            notes.stopObserving()
            Task {
                await noteAutosave.flush()
                await captureNoteAutosave.flush()
            }
            clock?.cancel()
            clock = nil
            // A closed Library holds no views or thumbnails (idle memory); the rows stay for a quick reopen.
            model.releaseThumbnails()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.isVisible != true else { return }
                self.window?.contentView = nil
                self.window = nil
            }
            // Screen Recording still missing: the standalone banner takes over.
            DispatchQueue.main.async { PermissionWindowController.shared.checkAndShowIfNeeded() }
        }
    }

    func refreshClock() { model.refreshClock(leavingSoon: Self.rule()) }

    /// Today / Yesterday and Leaving soon move with the clock and the cleanup settings.
    private func startClock() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                await CleanupService.shared.refreshKept()
                self?.model.refreshClock(leavingSoon: Self.rule())
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    // MARK: Actions (on the given captures, usually the selection)

    func copy(_ ids: [UUID]) {
        let urls = ids.compactMap(model.capture).map(model.fileURL)
        let items = urls.compactMap(ShelfPasteboard.item(for:))
        if items.count < urls.count, let missing = urls.first(where: { ShelfPasteboard.item(for: $0) == nil }) {
            LibraryServices.log.error("Copy: could not read \(missing.path, privacy: .private)")
            CaptureToast.shared.problem("Couldn’t copy the capture", detail: PinController.unreadable(missing), on: window?.screen)
        }
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items)
    }

    /// Copy for AI, in the given order (the selection's), at most ten.
    func copyForAI(_ ids: [UUID]) {
        let sources = ids.compactMap(model.capture).map { CopyForAIService.Source(file: model.fileURL(for: $0), capture: $0) }
        CopyForAIService.copy(sources, screen: window?.screen)
    }

    func reveal(_ ids: [UUID]) {
        let all = ids.compactMap(model.capture).map(model.fileURL)
        let urls = all.filter { FileManager.default.fileExists(atPath: $0.path) }
        if urls.count < all.count {
            CaptureToast.shared.problem("Couldn’t show the file in Finder", detail: "The file is missing. It may have been moved or deleted.",
                                        on: window?.screen)
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Double-click, Edit, ⌘E: the editor.
    func edit(_ id: UUID) {
        EditorServices.open(id)
    }

    /// "Open" in the context menu: the default app.
    func open(_ id: UUID) {
        guard let capture = model.capture(id) else { return }
        NSWorkspace.shared.open(model.fileURL(for: capture))
    }

    /// Star or unstar together, following the first capture (the one the detail pane shows).
    func toggleStar(_ ids: [UUID]) {
        guard let first = ids.first.flatMap(model.capture) else { return }
        Task {
            await model.setStarred(ids, !first.starred)
            ShelfController.shared.refresh()
        }
    }

    /// Keep as Text: the capture's text becomes a note (the first of several).
    func keepAsText(_ ids: [UUID]) {
        guard let id = ids.first else { return }
        NoteService.shared.keepAsText(id, screen: window?.screen)
    }

    /// The captures an action on `id` applies to: the selection when `id` is in it, otherwise `id` alone.
    func targets(for id: UUID) -> [UUID] { model.selection.targets(for: id, order: model.order) }

    /// VoiceOver actions of a tile or row, the context menu's.
    func accessibilityActions(for id: UUID) -> [NSAccessibilityCustomAction] {
        let starred = model.capture(id)?.starred ?? false
        let actions: [(String, () -> Void)] = [
            ("Edit", { [weak self] in self?.edit(id) }),
            ("Copy", { [weak self] in guard let self else { return }; copy(targets(for: id)) }),
            ("Copy for AI", { [weak self] in guard let self else { return }; copyForAI(targets(for: id)) }),
            ("Keep as Text", { [weak self] in self?.keepAsText([id]) }),
            ("Add to Shelf", { [weak self] in guard let self else { return }; addToShelf(targets(for: id)) }),
            ("Pin", { [weak self] in guard let self else { return }; PinController.shared.pin(targets(for: id)) }),
            (starred ? "Unstar" : "Star", { [weak self] in guard let self else { return }; toggleStar(targets(for: id)) }),
            ("Show in Finder", { [weak self] in guard let self else { return }; reveal(targets(for: id)) }),
            ("Move to Trash", { [weak self] in guard let self else { return }; delete(targets(for: id)) }),
        ]
        return actions.map { name, run in
            NSAccessibilityCustomAction(name: name) { MainActor.assumeIsolated { run() }; return true }
        }
    }

    func addToShelf(_ ids: [UUID]) {
        Task {
            await model.addToShelf(ids)
            ShelfController.shared.show()
        }
    }

    func delete(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        Task {
            let failures = await model.delete(ids)
            ShelfController.shared.refresh()
            CaptureTrash.report(failures, on: window?.screen)
        }
    }

    // MARK: Text (Phase 11)

    /// Keep as text on a capture that has a note, or after keeping one: the Text view with that note.
    func showNote(_ id: UUID) {
        show()
        if model.askMode { LibraryAskService.leave(model) }
        model.filter = .text
        Task {
            // The observation may not have the new note yet.
            for _ in 0..<20 where !notes.notes.contains(where: { $0.id == id }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            notes.reveal(id)
        }
    }

    func selectNote(_ id: UUID) {
        guard notes.selectedID != id else { return }
        Task { await noteAutosave.flush() }
        notes.selectedID = id
    }

    func noteChanged(_ id: UUID, body: String) {
        noteAutosave.changed(id: id, body: body)
    }

    /// Leaving the Text view saves what is being typed.
    func filterChanged(from old: LibraryFilter, to new: LibraryFilter) {
        if old == .text, new != .text { Task { await noteAutosave.flush() } }
    }

    /// Copy text (Markdown markers dropped) or Copy as Markdown (the body as written).
    func copyNote(_ id: UUID, markdown: Bool) {
        Task {
            await noteAutosave.flush()
            guard let body = await notes.body(for: id) else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if markdown {
                pasteboard.declareTypes([.string, NSPasteboard.PasteboardType("net.daringfireball.markdown")], owner: nil)
                pasteboard.setString(body, forType: .string)
                pasteboard.setString(body, forType: NSPasteboard.PasteboardType("net.daringfireball.markdown"))
            } else {
                pasteboard.setString(NoteFile.plainText(of: body), forType: .string)
            }
        }
    }

    /// Clean-up applied (true) or undone (false) in the editor: saved after the text.
    func setNoteCleaned(_ id: UUID, _ cleaned: Bool) {
        Task {
            await noteAutosave.flush()
            try? await AppServices.captureStore?.setNoteCleaned(id: id, cleaned)
        }
    }

    func revealNote(_ note: Note) {
        NSWorkspace.shared.activateFileViewerSelecting([NoteService.shared.fileURL(note)])
    }

    /// Delete: the .md file goes to the Trash (after saving what was typed); the capture stays.
    func trashNote(_ id: UUID) {
        Task {
            await noteAutosave.flush()
            NoteService.shared.trash(id)
        }
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
        } else if !model.selectedIDs.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// The files Quick Look shows: the selection in display order.
    var quickLookURLs: [URL] { model.selectedIDs.compactMap(model.capture).map(model.fileURL) }

    func selectionChanged() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible else { return }
        QLPreviewPanel.shared().reloadData()
    }

    // MARK: Keyboard

    /// Keys for the grid and list while no text field is being edited. Returns true when handled.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if model.filter == .text { return handleTextKey(event, flags: flags) }
        let ids = model.selectedIDs
        switch event.keyCode {
        case 123, 124, 125, 126:   // ← → ↓ ↑
            guard flags.subtracting(.shift).isEmpty else { return false }
            let direction: GridNavigation.Direction = switch event.keyCode {
            case 123: .left
            case 124: .right
            case 125: .down
            default: .up
            }
            model.move(direction, columns: model.gridColumns, extend: flags.contains(.shift))
            selectionChanged()
            return true
        case 49 where flags.isEmpty:   // Space
            toggleQuickLook()
            return true
        case 36, 76:   // Return, Enter
            guard flags.isEmpty, !ids.isEmpty else { return false }
            model.detailOpen = true
            return true
        case 51, 117:   // Delete, Forward Delete (also with ⌘)
            guard flags.subtracting(.command).isEmpty, !ids.isEmpty else { return false }
            delete(ids)
            return true
        case 53:   // Escape
            if model.detailOpen && model.viewMode == .list { model.detailOpen = false } else { model.selection.clear() }
            return true
        default:
            break
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c", !ids.isEmpty {
            copyForAI(ids)   // ⇧⌘C
            return true
        }
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "c" where !ids.isEmpty:
            copy(ids)
            return true
        case "a":
            model.selectAll()
            return true
        case "f":
            model.searchFocusRequests += 1
            return true
        case "e" where !ids.isEmpty:
            ids.forEach(edit)
            return true
        case "w":
            window?.performClose(nil)
            return true
        default:
            return false
        }
    }
}

extension LibraryWindowController {
    /// Keys in the Text view outside the editor: ↑ ↓ move through the notes, ⌘F searches, ⌘W closes,
    /// Delete moves the selected note to the Trash.
    fileprivate func handleTextKey(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        switch event.keyCode {
        case 125 where flags.isEmpty, 126 where flags.isEmpty:
            let visible = notes.visible
            guard !visible.isEmpty else { return true }
            let index = notes.selectedID.flatMap { id in visible.firstIndex { $0.id == id } } ?? -1
            let next = event.keyCode == 125 ? min(index + 1, visible.count - 1) : max(index - 1, 0)
            selectNote(visible[next].id)
            return true
        case 51 where flags.subtracting(.command).isEmpty, 117 where flags.subtracting(.command).isEmpty:
            guard let id = notes.selectedID else { return false }
            trashNote(id)
            return true
        default:
            break
        }
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "f":
            model.searchFocusRequests += 1
            return true
        case "w":
            window?.performClose(nil)
            return true
        default:
            return false
        }
    }
}

/// Routes keys to the controller unless a text field is being edited, and hosts Quick Look.
final class LibraryWindow: NSWindow {
    weak var controller: LibraryWindowController?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !(firstResponder is NSText), controller?.handleKey(event) == true { return }
        super.sendEvent(event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

extension LibraryWindow: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        controller?.quickLookURLs.count ?? 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard let urls = controller?.quickLookURLs, urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }

    /// Arrow keys in Quick Look move the Library's selection, as in Finder.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, [123, 124, 125, 126].contains(event.keyCode) else { return false }
        return controller?.handleKey(event) ?? false
    }
}
