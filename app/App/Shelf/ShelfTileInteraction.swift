// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShelf
import SwiftUI

/// The AppKit layer of a tile: hover (works while Kappe is inactive), click and Cmd/Shift-click
/// selection, double-click to open, the context menu, and dragging every selected tile out.
struct ShelfTileInteraction: NSViewRepresentable {
    let capture: Capture
    let model: ShelfModel
    let controller: ShelfController
    let thumbnail: CGImage?
    @Binding var hovering: Bool

    func makeNSView(context: Context) -> TileView {
        let view = TileView()
        update(view)
        return view
    }

    func updateNSView(_ view: TileView, context: Context) { update(view) }

    private func update(_ view: TileView) {
        view.captureID = capture.id
        view.model = model
        view.controller = controller
        view.thumbnail = thumbnail
        view.onHover = { hovering = $0 }
    }

    final class TileView: NSView, NSDraggingSource {
        var captureID: UUID?
        weak var model: ShelfModel?
        weak var controller: ShelfController?
        var thumbnail: CGImage?
        var onHover: (Bool) -> Void = { _ in }
        private var mouseDownPoint: NSPoint?
        private var dragStarted = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }

        // MARK: Click, select, open

        override func mouseDown(with event: NSEvent) {
            guard let id = captureID, let model else { return }
            if event.clickCount == 2 {
                controller?.edit(id)
                return
            }
            mouseDownPoint = event.locationInWindow
            dragStarted = false
            let flags = event.modifierFlags
            if flags.contains(.command) {
                model.selection.click(id, modifier: .command, order: model.order)
            } else if flags.contains(.shift) {
                model.selection.click(id, modifier: .shift, order: model.order)
            } else if !model.selection.selected.contains(id) {
                // A plain click on an unselected tile selects it alone; on a selected tile it
                // keeps the selection so the whole selection can be dragged.
                model.selection.click(id, modifier: .none, order: model.order)
            }
        }

        override func mouseUp(with event: NSEvent) {
            defer { mouseDownPoint = nil }
            guard !dragStarted, let id = captureID, let model, event.clickCount == 1,
                  event.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
            model.selection.click(id, modifier: .none, order: model.order)
        }

        // MARK: Drag out

        override func mouseDragged(with event: NSEvent) {
            guard !dragStarted, let start = mouseDownPoint, let id = captureID, let model, let controller else { return }
            let p = event.locationInWindow
            guard hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
            dragStarted = true

            let ids = model.selection.targets(for: id, order: model.order)
            let captures = controller.captures(ids)
            var items: [NSDraggingItem] = []
            for (index, capture) in captures.enumerated() {
                guard let pasteboardItem = ShelfPasteboard.item(for: model.fileURL(for: capture)) else { continue }
                let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
                let offset = CGFloat(index) * 6   // stacked behind the tile under the pointer
                let frame = bounds.offsetBy(dx: offset, dy: -offset)
                item.setDraggingFrame(frame, contents: dragImage(for: capture.id))
                items.append(item)
            }
            guard !items.isEmpty else { return }
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
            session.draggingFormation = .pile
            controller.dragChanged(active: true)   // the Shelf does not hide mid-drag
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            controller?.dragChanged(active: false)
        }

        private func dragImage(for id: UUID) -> NSImage {
            let image = model?.thumbnails[id] ?? (id == captureID ? thumbnail : nil)
            guard let image else { return NSImage(size: bounds.size) }
            return NSImage(cgImage: image, size: bounds.size)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .generic] : []
        }

        // MARK: Context menu

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let id = captureID, let model, let controller else { return nil }
            let ids = model.selection.targets(for: id, order: model.order)
            let starred = controller.captures([id]).first?.starred ?? false
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem(ids.count > 1 ? "Copy \(ids.count) Captures" : "Copy") { controller.copy(ids) })
            menu.addItem(ClosureMenuItem(ids.count > 1 ? "Copy \(ids.count) for AI" : "Copy for AI", key: "c",
                                         modifiers: [.command, .shift]) { controller.copyForAI(ids) })
            menu.addItem(ClosureMenuItem("Keep as Text") { NoteService.shared.keepAsText(id, screen: self.window?.screen) })
            menu.addItem(ClosureMenuItem("Show in Finder") { controller.reveal(ids) })
            menu.addItem(ClosureMenuItem(starred ? "Unstar" : "Star") { controller.toggleStar(id) })
            menu.addItem(ClosureMenuItem("Edit") { controller.edit(id) })
            menu.addItem(ClosureMenuItem("Open") { controller.open(id) })
            menu.addItem(ClosureMenuItem(ids.count > 1 ? "Pin \(ids.count) Captures" : "Pin") { PinController.shared.pin(ids) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(ids.count > 1 ? "Move \(ids.count) to Trash" : "Move to Trash") { controller.delete(ids) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Clear Shelf") { controller.clear() })
            return menu
        }
    }
}

/// An NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    /// `key` and `modifiers` show a shortcut next to the title (and work while the menu is open).
    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        if !key.isEmpty { keyEquivalentModifierMask = modifiers }
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
