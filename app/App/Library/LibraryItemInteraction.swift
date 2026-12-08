// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import SwiftUI

/// The AppKit layer over a grid tile or list row: click and ⌘/⇧-click selection, double-click to open,
/// the context menu, and dragging the selection out exactly like the Shelf (file URL plus PNG data).
struct LibraryItemInteraction: NSViewRepresentable {
    let model: LibraryModel
    let controller: LibraryWindowController
    let id: UUID
    /// False for the detail preview: it drags, but does not change the selection.
    var selects = true
    var onHover: (Bool) -> Void = { _ in }
    /// The part of the view the dragged image starts from (the thumbnail).
    let dragFrame: (NSRect) -> NSRect

    func makeNSView(context: Context) -> ItemView { update(ItemView()) }
    func updateNSView(_ view: ItemView, context: Context) { _ = update(view) }

    private func update(_ view: ItemView) -> ItemView {
        view.id = id
        view.model = model
        view.controller = controller
        view.selects = selects
        view.onHover = onHover
        view.dragFrame = dragFrame
        return view
    }

    final class ItemView: NSView, NSDraggingSource {
        var id: UUID?
        weak var model: LibraryModel?
        weak var controller: LibraryWindowController?
        var selects = true
        var onHover: (Bool) -> Void = { _ in }
        var dragFrame: (NSRect) -> NSRect = { $0 }
        private var mouseDownPoint: NSPoint?
        private var dragStarted = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }

        // MARK: Click, select, open

        override func mouseDown(with event: NSEvent) {
            guard let id, let model else { return }
            window?.makeFirstResponder(nil)   // leave the search or note field, so the keys reach the Library
            if event.clickCount == 2 {
                controller?.edit(id)
                return
            }
            mouseDownPoint = event.locationInWindow
            dragStarted = false
            guard selects else { return }
            let flags = event.modifierFlags
            if flags.contains(.command) {
                model.click(id, modifier: .command)
            } else if flags.contains(.shift) {
                model.click(id, modifier: .shift)
            } else if !model.selection.selected.contains(id) {
                // On a selected item a plain click keeps the selection, so all of it can be dragged.
                model.click(id, modifier: .none)
            }
        }

        override func mouseUp(with event: NSEvent) {
            defer { mouseDownPoint = nil }
            guard selects, !dragStarted, let id, let model, event.clickCount == 1,
                  event.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
            model.click(id, modifier: .none)
        }

        // MARK: Drag out

        override func mouseDragged(with event: NSEvent) {
            guard !dragStarted, let start = mouseDownPoint, let id, let model else { return }
            let p = event.locationInWindow
            guard hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
            dragStarted = true

            let ids = selects ? model.selection.targets(for: id, order: model.order) : [id]
            let frame = dragFrame(bounds)
            var items: [NSDraggingItem] = []
            for (index, capture) in ids.compactMap(model.capture).enumerated() {
                guard let pasteboardItem = ShelfPasteboard.item(for: model.fileURL(for: capture)) else { continue }
                let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
                let offset = CGFloat(index) * 6   // stacked behind the item under the pointer, as on the Shelf
                item.setDraggingFrame(frame.offsetBy(dx: offset, dy: -offset), contents: dragImage(for: capture.id, size: frame.size))
                items.append(item)
            }
            guard !items.isEmpty else { return }
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
            session.draggingFormation = .pile
        }

        private func dragImage(for id: UUID, size: NSSize) -> NSImage {
            guard let image = model?.thumbnail(id) else { return NSImage(size: size) }
            return NSImage(cgImage: image, size: size)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .generic] : []
        }

        // MARK: Context menu

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let id, let model, let controller else { return nil }
            if selects, !model.selection.selected.contains(id) { model.click(id, modifier: .none) }
            let ids = selects ? model.selection.targets(for: id, order: model.order) : [id]
            let starred = model.capture(id)?.starred ?? false
            let many = ids.count > 1
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem("Edit") { controller.edit(id) })
            menu.addItem(ClosureMenuItem("Open") { controller.open(id) })
            menu.addItem(ClosureMenuItem("Quick Look") { controller.toggleQuickLook() })
            menu.addItem(ClosureMenuItem(many ? "Pin \(ids.count) Captures" : "Pin") { PinController.shared.pin(ids) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(many ? "Copy \(ids.count) Captures" : "Copy") { controller.copy(ids) })
            menu.addItem(ClosureMenuItem(many ? "Copy \(ids.count) for AI" : "Copy for AI", key: "c", modifiers: [.command, .shift]) {
                controller.copyForAI(ids)
            })
            menu.addItem(ClosureMenuItem("Keep as Text") { NoteService.shared.keepAsText(id, screen: self.window?.screen) })
            menu.addItem(ClosureMenuItem("Show in Finder") { controller.reveal(ids) })
            menu.addItem(ClosureMenuItem("Add to Shelf") { controller.addToShelf(ids) })
            menu.addItem(ClosureMenuItem(starred ? "Unstar" : "Star") { controller.toggleStar(ids) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(many ? "Move \(ids.count) to Trash" : "Move to Trash") { controller.delete(ids) })
            return menu
        }
    }
}
