// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeEditor
import KappeShelf
import SwiftUI

/// Opening the editor and telling the rest of Kappe that a capture's file changed.
@MainActor
enum EditorServices {
    /// Opens (or brings forward) the editor for a capture.
    static func open(_ id: UUID) {
        if let existing = EditorWindowController.open[id] {
            WindowPresenter.bringToFront(existing.window, center: false)
            return
        }
        Task {
            guard let capture = try? await AppServices.captureStore?.capture(id: id), capture.deletedAt == nil else {
                EditorSession.log.error("Editor: capture \(id, privacy: .public) is no longer in the Library")
                CaptureToast.shared.problem("Couldn’t open the editor", detail: "The capture is no longer in the Library.")
                return
            }
            guard let session = await EditorSession.open(capture, saveFolder: Settings.shared.saveFolder) else {
                CaptureToast.shared.problem("Couldn’t open the editor",
                                            detail: PinController.unreadable(capture.fileURL(saveFolder: Settings.shared.saveFolder)))
                return
            }
            guard EditorWindowController.open[id] == nil else { return }
            let controller = EditorWindowController(session: session)
            EditorWindowController.open[id] = controller
            controller.show()
        }
    }

    /// After a save: new thumbnails in the Shelf, menu panel and Library, and the text is read again.
    static func captureChanged(_ id: UUID) {
        ThumbnailCache.shared.invalidate(id: id)
        ShelfController.shared.model.reloadThumbnail(id: id)
        LibraryWindowController.shared.model.reloadThumbnail(id: id)
        LibraryServices.shared.captureSaved()
    }
}

/// One editor window (Editor-light.png, 1280 × 800).
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
    static var open: [UUID: EditorWindowController] = [:]
    /// design: 1280 × 800 frame. Minimum: the tool rail, the 280 pt inspector and a usable canvas.
    static let size = NSSize(width: 1280, height: 800)
    static let minimumSize = NSSize(width: EditorLayoutMetrics.minimumWidth, height: EditorLayoutMetrics.minimumHeight)

    let session: EditorSession
    let window: EditorWindow
    private var closing = false

    init(session: EditorSession) {
        self.session = session
        window = EditorWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("editor")
        window.title = session.title
        // The header is the title bar: no toolbar, traffic lights placed by WindowChrome (see there for why).
        WindowChrome.configure(window)
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumSize
        window.delegate = self
        window.controller = self
        let host = ChromeHostingView(rootView: EditorView(session: session, controller: self).environment(Settings.shared))
        host.sizingOptions = []
        host.onLayout = { [weak self] in self?.placeTrafficLights() }
        // The design's size, smaller on small screens (see WindowChrome.install).
        var size = Self.size
        if let visible = NSScreen.main?.visibleFrame {
            size = NSSize(width: min(size.width, visible.width - 40), height: min(size.height, visible.height - 40))
        }
        WindowChrome.install(host, in: window, size: size)
    }

    func show() {
        placeTrafficLights()
        WindowPresenter.bringToFront(window, center: true)
    }

    /// Editor-light.png: the traffic lights 20 pt from the left edge, centred in the 56 pt header.
    static let trafficLights = WindowChrome.TrafficLights(inset: 20, centreY: EditorStyle.headerHeight / 2)

    func placeTrafficLights() { WindowChrome.place(Self.trafficLights, in: window) }

    func windowDidResize(_ notification: Notification) { placeTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { placeTrafficLights() }

    /// Done: saves and closes.
    func done() {
        Task {
            guard await session.save() else { return }   // failed: the window stays open with the edits
            closing = true
            window.close()
        }
    }

    /// After a save found the file changed in another app: this editor closes (nothing to save) and a new
    /// one opens on the current file.
    func reopenFresh() {
        let id = session.capture.id
        closing = true
        window.close()
        EditorServices.open(id)
    }

    /// Unsaved edits, as the close button would save them.
    var needsSave: Bool { !closing && (session.hasChanges || session.model.isCropping) }

    /// The close button keeps the edits too: they are non-destructive, the original stays.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closing || (!session.hasChanges && !session.model.isCropping) { return true }
        Task {
            guard await session.save() else { return }   // failed: the window stays open with the edits
            closing = true
            window.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        Self.open[session.capture.id] = nil
        // The view holds this controller: dropping it after the close ends the cycle, so the session and its
        // images are released.
        let window = window
        DispatchQueue.main.async { window.contentView = nil }
    }

    // MARK: Keyboard

    /// ⌘ shortcuts of the editor. Kappe has no menu bar, so the window handles them.
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let model = session.model
        let shift = flags.contains(.shift)
        let editingText = window.firstResponder is LabelTextView
        switch (key, shift) {
        case ("z", false): if editingText { return false }; model.undo()
        case ("z", true): if editingText { return false }; model.redo()
        case ("d", false): model.duplicateSelection()
        case ("a", false): if editingText { return false }; model.selectAll()
        case ("c", false): if editingText { return false }; session.copyImage()
        case ("c", true): if editingText { return false }; session.copyForAI()
        case ("s", true): session.saveAs()
        case ("s", false): Task { await session.save(); if session.startedFresh { reopenFresh() } }
        case ("]", false): model.arrange(.forward)
        case ("[", false): model.arrange(.backward)
        case ("]", true), ("}", true): model.arrange(.front)
        case ("[", true), ("{", true): model.arrange(.back)
        case ("=", _), ("+", _): session.canvas?.zoomIn()
        case ("-", false): session.canvas?.zoomOut()
        case ("0", false): session.canvas?.zoomToFit()
        case ("1", false): session.canvas?.zoom(to: 1)
        case ("w", false): window.performClose(nil)
        default:
            if event.keyCode == 36 || event.keyCode == 76 { done(); return true }   // ⌘Return: Done
            return false
        }
        return true
    }
}

final class EditorWindow: NSWindow {
    weak var controller: EditorWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let controller, MainActor.assumeIsolated({ controller.handleKeyEquivalent(event) }) { return true }
        return super.performKeyEquivalent(with: event)
    }
}
