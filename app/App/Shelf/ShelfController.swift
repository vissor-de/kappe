// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShelf
import SwiftUI

/// Owns the Shelf panel: shows it after captures, sizes and places it, and runs tile actions.
@MainActor
final class ShelfController {
    static let shared = ShelfController()

    let model = ShelfModel(
        store: AppServices.captureStore,
        cache: .shared,
        folder: { Settings.shared.saveFolder })
    private var panel: ShelfPanel?
    private var displayID: CGDirectDisplayID?
    /// The auto-hide timer (Settings › General › "Hide the Shelf automatically") and the task waiting for it.
    private var autoHide = ShelfAutoHide(enabled: Settings.shared.shelfAutoHide)
    private var autoHideTask: Task<Void, Never>?
    /// Bumped on every present and hide, so a fade that is overtaken does not hide the Shelf.
    private var generation = 0
    private var menuObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    private init() {
        observePosition()
        observeAutoHideSetting()
        observeMenus()
        // A display connected, unplugged or rearranged: the Shelf docks to its edge again (on the main
        // display when its own one is gone). Lives as long as the app.
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ShelfController.shared.layout() }
        }
    }

    // MARK: Showing

    /// After a capture with "Show on Shelf" on: the Shelf comes up on that capture's display.
    func captureSaved(displayID: CGDirectDisplayID?) {
        if let displayID { self.displayID = displayID }
        Task {
            await model.reload()
            present(.capture)
        }
    }

    /// Menu bar "Show Shelf": it stays until the pointer has been over it and left.
    func show() {
        Task {
            await model.reload()
            present(.menu)
        }
    }

    /// The Library changed captures (star, delete): redraw the Shelf if it is showing.
    func refresh() {
        Task {
            await model.reload()
            guard panel?.isVisible == true else { return }
            if model.items.isEmpty { hide() } else { layout() }
        }
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// Close button: hidden until the next capture or Show Shelf.
    func hide() {
        generation += 1
        autoHideTask?.cancel()
        autoHide.hidden()
        panel?.orderOut(nil)
        // A hidden Shelf holds no views or thumbnails (idle memory); the next present makes them again.
        // Released after this turn: Hide Shelf runs from the Shelf's own context menu.
        let old = panel
        panel = nil
        DispatchQueue.main.async { withExtendedLifetime(old) {} }
        model.releaseThumbnails(keeping: Set(model.items.prefix(MenuPanelController.shelfThumbnailCount).map(\.id)))
    }

    private func present(_ how: ShelfAutoHide.Opening) {
        let panel = panel ?? makePanel()
        self.panel = panel
        generation += 1
        layout()
        Benchmark.conceal(panel)
        // A fade that was under way is overtaken: through the animator, which replaces its running animation.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
        updateAutoHide { $0.opened(how, at: $1) }
        syncPointer()   // a Shelf that comes up under the pointer is already hovered
    }

    private func makePanel() -> ShelfPanel {
        let panel = ShelfPanel()
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        panel.onKeyFocus = { [weak self] focused in
            self?.updateAutoHide { focused ? $0.began(.keyboard, at: $1) : $0.ended(.keyboard, at: $1) }
        }
        let host = NSHostingView(rootView: ShelfView(model: model, controller: self))
        host.sizingOptions = []   // the controller sizes the panel (ShelfLayout), not SwiftUI
        let container = ShelfHoverView()
        container.onHover = { [weak self] inside in
            self?.updateAutoHide { inside ? $0.began(.pointer, at: $1) : $0.ended(.pointer, at: $1) }
        }
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        return panel
    }

    // MARK: Auto-hide

    /// Seconds on a steady clock, for ShelfAutoHide.
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func updateAutoHide(_ change: (inout ShelfAutoHide, TimeInterval) -> Void) {
        change(&autoHide, Self.now)
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard let deadline = autoHide.deadline else { return }
        autoHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline - Self.now)))
            guard !Task.isCancelled, let self, self.autoHide.shouldHide(at: Self.now) else { return }
            self.fadeOut()
        }
    }

    /// 0.2 s fade, then hidden; the captures stay on the Shelf.
    private func fadeOut() {
        guard let panel, panel.isVisible else { return }
        let generation = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = ShelfAutoHide.fadeDuration
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                let controller = ShelfController.shared
                guard controller.generation == generation else { return }   // a capture brought it back meanwhile
                controller.hide()
                panel.alphaValue = 1
            }
        })
    }

    /// The pointer hold from where the pointer really is: tracking areas can miss an exit while a menu or a
    /// drag runs, and say nothing when the Shelf appears under a still pointer.
    private func syncPointer() {
        guard let panel, panel.isVisible else { return }
        let inside = NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
        guard inside != autoHide.holds.contains(.pointer) else { return }
        updateAutoHide { inside ? $0.began(.pointer, at: $1) : $0.ended(.pointer, at: $1) }
    }

    /// A tile drag out of the Shelf started or ended (ShelfTileInteraction).
    func dragChanged(active: Bool) {
        updateAutoHide { active ? $0.began(.drag, at: $1) : $0.ended(.drag, at: $1) }
        if !active { syncPointer() }
    }

    /// Context menus run their own tracking loop. A menu that opens with the pointer over the Shelf is
    /// the Shelf's (its tiles' or its background's); its end restarts the timer.
    private func observeMenus() {
        let center = NotificationCenter.default
        menuObservers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let controller = ShelfController.shared
                guard let panel = controller.panel, panel.isVisible,
                      NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) else { return }
                controller.updateAutoHide { $0.began(.menu, at: $1) }
            }
        })
        menuObservers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let controller = ShelfController.shared
                guard controller.autoHide.holds.contains(.menu) else { return }
                controller.updateAutoHide { $0.ended(.menu, at: $1) }
                controller.syncPointer()
            }
        })
    }

    private func observeAutoHideSetting() {
        withObservationTracking {
            _ = Settings.shared.shelfAutoHide
        } onChange: {
            Task { @MainActor in
                let controller = ShelfController.shared
                controller.updateAutoHide { $0.setEnabled(Settings.shared.shelfAutoHide, at: $1) }
                controller.observeAutoHideSetting()
            }
        }
    }

    /// Height from the tile count, capped by the screen; top edge fixed at the design margin.
    func layout() {
        guard let panel else { return }
        guard let screen = displayID.flatMap({ id in NSScreen.screens.first { $0.displayID == id } }) ?? NSScreen.main
                ?? NSScreen.screens.first else { return }   // no display attached right now
        let visible = screen.visibleFrame
        let height = ShelfLayout.panelHeight(count: model.items.count, captionHeight: ShelfStyle.captionHeight,
                                             available: ShelfLayout.availableHeight(visibleFrame: visible))
        let frame = ShelfLayout.panelFrame(height: height, visibleFrame: visible, position: Settings.shared.shelfPosition)
        panel.setFrame(frame, display: true)
    }

    private func observePosition() {
        withObservationTracking {
            _ = Settings.shared.shelfPosition
        } onChange: {
            Task { @MainActor in
                ShelfController.shared.layout()
                ShelfController.shared.observePosition()
            }
        }
    }

    // MARK: Actions

    func clear() {
        Task {
            await model.clear()
            hide()
        }
    }

    func toggleStar(_ id: UUID) {
        Task { await model.toggleStar(id) }
    }

    func delete(_ ids: [UUID]) {
        Task {
            let failures = await model.delete(ids)
            afterRemoval()
            CaptureTrash.report(failures, on: nil)
        }
    }

    private func afterRemoval() {
        if model.items.isEmpty { hide() } else { layout() }
    }

    func copy(_ ids: [UUID]) {
        let urls = captures(ids).map(model.fileURL)
        let items = urls.compactMap(ShelfPasteboard.item(for:))
        if items.count < urls.count, let missing = urls.first(where: { ShelfPasteboard.item(for: $0) == nil }) {
            CaptureCoordinator.log.error("Shelf copy: could not read \(missing.path, privacy: .private)")
            CaptureToast.shared.problem("Couldn’t copy the capture", detail: PinController.unreadable(missing), on: nil)
        }
        guard !items.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    /// Copy for AI, in the given order (the selection's), at most ten.
    func copyForAI(_ ids: [UUID]) {
        let sources = captures(ids).map { CopyForAIService.Source(file: model.fileURL(for: $0), capture: $0) }
        CopyForAIService.copy(sources, screen: panel?.screen)
    }

    func reveal(_ ids: [UUID]) {
        NSWorkspace.shared.activateFileViewerSelecting(captures(ids).map { model.fileURL(for: $0) })
    }

    /// Double-click and Edit: the editor.
    func edit(_ id: UUID) {
        EditorServices.open(id)
    }

    /// "Open" in the context menu: the default app.
    func open(_ id: UUID) {
        guard let capture = captures([id]).first else { return }
        NSWorkspace.shared.open(model.fileURL(for: capture))
    }

    // MARK: Keyboard

    /// Keys while the panel has keyboard focus (ShelfKeyCommand). True when used.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        var modifiers: ShelfKeyCommand.Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        guard let command = ShelfKeyCommand.command(keyCode: Int(event.keyCode), characters: event.charactersIgnoringModifiers,
                                                    modifiers: modifiers) else { return false }
        let order = model.order
        if case let .move(step, extend) = command {
            if let id = model.selection.move(by: step, extend: extend, order: order) { announceFocus(id) }
            return true
        }
        if command == .hide { hide(); return true }
        if command == .selectAll { model.selection.selectAll(order); return true }
        guard let cursor = model.selection.cursor ?? order.first(where: model.selection.selected.contains) else { return true }
        let targets = model.selection.targets(for: cursor, order: order)
        switch command {
        case .edit: edit(cursor)
        case .copy: copy(targets)
        case .copyForAI: copyForAI(targets)
        case .pin: PinController.shared.pin(targets)
        case .star: toggleStar(cursor)
        case .delete: delete(targets)
        case .move, .hide, .selectAll: break
        }
        return true
    }

    /// VoiceOver activated a tile: the panel takes keyboard focus so the Shelf's keys work.
    func takeKeyboardFocus() {
        guard let panel, panel.isVisible else { return }
        panel.makeKey()
    }

    /// VoiceOver reads the capture the arrow keys moved to.
    private func announceFocus(_ id: UUID) {
        guard let capture = captures([id]).first, let panel else { return }
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: ShelfTitle.fallback(for: capture), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func captures(_ ids: [UUID]) -> [Capture] {
        ids.compactMap { id in model.items.first { $0.id == id } }
    }
}

/// The panel's content: tells the controller when the pointer enters or leaves the whole Shelf, also while
/// Kappe is not the active app.
final class ShelfHoverView: NSView {
    var onHover: (Bool) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}

/// Floating, non-activating: clicking or dragging tiles never takes focus from the app in front.
final class ShelfPanel: NSPanel {
    /// A key press while the panel has keyboard focus; true when the Shelf used it.
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// The panel gained (true) or lost keyboard focus.
    var onKeyFocus: (Bool) -> Void = { _ in }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// With VoiceOver on, activating a tile gives the panel keyboard focus, so the Shelf's keys work.
    /// Otherwise clicks leave the focus with the app in front.
    override var becomesKeyOnlyIfNeeded: Bool {
        get { !NSWorkspace.shared.isVoiceOverEnabled }
        set {}
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey(event) { return }
        super.sendEvent(event)
    }

    override func becomeKey() {
        super.becomeKey()
        onKeyFocus(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyFocus(false)
    }
}

/// Pasteboard items for drag-out and Copy: the file URL plus PNG data.
enum ShelfPasteboard {
    static func item(for fileURL: URL) -> NSPasteboardItem? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let item = NSPasteboardItem()
        item.setString(fileURL.absoluteString, forType: .fileURL)
        if let png = pngData(fileURL) { item.setData(png, forType: .png) }
        return item
    }

    /// The file itself when it is a PNG, otherwise (JPEG setting) converted.
    private static func pngData(_ url: URL) -> Data? {
        if url.pathExtension.lowercased() == "png" { return try? Data(contentsOf: url) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
