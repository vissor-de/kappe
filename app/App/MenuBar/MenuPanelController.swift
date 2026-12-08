// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeShortcuts
import KappeCapture
import KappeCore
import SwiftUI

/// The menu bar item and its custom panel (Menu-light.png / Menu-dark.png). Left click opens the
/// panel under the icon like a native menu; right click shows a plain fallback menu.
@MainActor
final class MenuPanelController: NSObject, NSWindowDelegate {
    static let shared = MenuPanelController()
    static let shelfID = "shelf"

    private let model = MenuPanelModel()
    /// The Shelf row shows this many thumbnails (MenuPanelView).
    static let shelfThumbnailCount = 4
    private var statusItem: NSStatusItem?
    private var panel: MenuPanel?
    private var monitors: [Any] = []

    /// Rows in three groups: captures, tools, then Library / Settings / Quit.
    private(set) var sections: [[MenuEntry]] = []

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(named: "MenuBarIcon")
            button.image?.isTemplate = true
            button.setAccessibilityLabel("Kappe")
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        statusItem = item
        // A benchmark run's icon stays invisible next to the user's own Kappe.
        if Benchmark.isActive { DispatchQueue.main.async { Benchmark.conceal(item.button?.window) } }
        sections = makeSections()
        model.entries = sections.flatMap { $0 }
        applyVisibility()
    }

    /// Settings › General › "Show Kappe in the menu bar". Off: the item is hidden (shortcuts keep working;
    /// opening Kappe again from Finder or Spotlight shows Settings, see AppDelegate).
    private func applyVisibility() {
        withObservationTracking {
            let visible = Settings.shared.showInMenuBar
            if statusItem?.isVisible != visible {
                if !visible { close() }
                statusItem?.isVisible = visible
            }
        } onChange: {
            Task { @MainActor in MenuPanelController.shared.applyVisibility() }
        }
    }

    // MARK: Rows

    /// Shortcuts can change in Settings; the rows are rebuilt (and the panel with them) when they did.
    private func refreshShortcutsIfChanged() {
        let fresh = makeSections()
        let signature = { (rows: [[MenuEntry]]) in
            rows.joined().map { entry -> String in
                if case let .shortcut(keys) = entry.accessory { return entry.id + keys } else { return entry.id }
            }
        }
        guard signature(fresh) != signature(sections) else { return }
        sections = fresh
        model.entries = fresh.flatMap { $0 }
        panel?.orderOut(nil)
        panel = nil
    }

    /// The shortcut as set in Settings › Shortcuts (empty when cleared).
    private func keys(_ item: KappeShortcut) -> String {
        Hotkeys.shared.shortcut(item).map(ShortcutRules.display) ?? ""
    }

    private func makeSections() -> [[MenuEntry]] {
        let capture = CaptureCoordinator.shared
        let captures: [MenuEntry] = [
            MenuEntry(id: "region", title: "Capture region", icon: "crop", accessory: .shortcut(keys(.region))) { capture.startRegionCapture() },
            MenuEntry(id: "window", title: "Capture window", icon: "app-window", accessory: .shortcut(keys(.window))) { capture.startWindowCapture() },
            MenuEntry(id: "screen", title: "Capture full screen", icon: "device-desktop", accessory: .shortcut(keys(.fullScreen))) { capture.startScreenCapture() },
            MenuEntry(id: "repeat", title: "Repeat last region", icon: "repeat", accessory: .shortcut(keys(.repeatLastRegion))) { capture.repeatLastRegion() },
            MenuEntry(id: "scrolling", title: "Scrolling capture", icon: "arrows-vertical", accessory: .shortcut(keys(.scrolling))) { capture.startScrollingCapture() },
            MenuEntry(id: "timer", title: "Timer", icon: "clock-hour-3", accessory: .chevron) {},
        ]
        let tools: [MenuEntry] = [   // Phase 8
            MenuEntry(id: "colour", title: "Pick colour", icon: "color-picker", accessory: .shortcut(keys(.pickColour))) { capture.startColourPicker() },
            MenuEntry(id: "measure", title: "Measure", icon: "ruler-measure", accessory: .shortcut(keys(.measure))) { capture.startMeasure() },
            MenuEntry(id: "grab", title: "Grab text", icon: "text-recognition", accessory: .shortcut(keys(.grabText))) { capture.startGrabText() },
            MenuEntry(id: "pin", title: "Pin last capture", icon: "pin", accessory: .shortcut(keys(.pinLastCapture))) { PinController.shared.pinLatest() },
        ]
        let app: [MenuEntry] = [
            MenuEntry(id: "library", title: "Open Library", icon: "photo", accessory: .shortcut("⌘L")) {
                LibraryWindowController.shared.show()
            },
            MenuEntry(id: "settings", title: "Settings", icon: "adjustments-horizontal", accessory: .shortcut("⌘,")) {
                SettingsWindowController.shared.show()
            },
            MenuEntry(id: "quit", title: "Quit Kappe", icon: "power", accessory: .shortcut("⌘Q")) { NSApp.terminate(nil) },
        ]
        return [captures, tools, app]
    }

    /// Arrow-key order: enabled rows, with the On Shelf header before Open Library.
    private var navigable: [String] {
        let enabled = { (rows: [MenuEntry]) in rows.filter(\.enabled).map(\.id) }
        return enabled(sections[0]) + enabled(sections[1]) + [Self.shelfID] + enabled(sections[2])
    }

    func activate(_ id: String) {
        if id == Self.shelfID {
            run { ShelfController.shared.show() }
            return
        }
        if id == "timer" {
            showTimerMenu()
            return
        }
        guard let entry = model.entries.first(where: { $0.id == id }), entry.enabled else { return }
        run(entry.action)
    }

    /// Closes the panel, then runs the action (captures also wait until the panel is off screen).
    func run(_ action: @escaping @MainActor () -> Void) {
        close()
        DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
    }

    /// Timer: the self-timer for the next captures (the same setting as T in the overlay).
    private func showTimerMenu() {
        let menu = NSMenu()
        let current = CaptureCoordinator.shared.timer
        for option in CaptureTimer.allCases {
            let title = option == .off ? "Off" : "\(option.seconds) seconds"
            let item = ClosureMenuItem(title) { CaptureCoordinator.shared.timer = option }
            item.state = option == current ? .on : .off
            menu.addItem(item)
        }
        let location = NSEvent.mouseLocation
        menu.popUp(positioning: nil, at: location, in: nil)
    }

    // MARK: Status item

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown {
            close()
            showFallbackMenu()
        } else if (event?.clickCount ?? 1) >= 2 {
            // Double-click: the Library.
            close()
            LibraryWindowController.shared.show()
        } else if panel?.isVisible == true {
            close()
        } else {
            open()
        }
    }

    /// Right click: a plain menu with Settings and Quit, in case the panel misbehaves.
    private func showFallbackMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let settings = ClosureMenuItem("Settings…") { SettingsWindowController.shared.show() }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = ClosureMenuItem("Quit Kappe") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: Panel

    func open() {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        refreshShortcutsIfChanged()
        model.highlighted = nil
        model.navigable = navigable
        Task {
            let shelf = ShelfController.shared.model
            await shelf.reload()
            // Thumbnails let go while the Shelf was hidden come back for the panel's row.
            for capture in shelf.items.prefix(Self.shelfThumbnailCount) { shelf.loadThumbnail(for: capture) }
        }

        let panel = panel ?? makePanel()
        self.panel = panel
        let size = panel.contentView?.fittingSize ?? CGSize(width: 312, height: 600)
        // Under the icon, 6 pt below the menu bar (Menu-light.png), left edges aligned like a native menu.
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var x = anchor.minX
        if x + size.width > visible.maxX - 6 { x = visible.maxX - 6 - size.width }
        x = max(x, visible.minX + 6)
        let frame = CGRect(x: x, y: anchor.minY - 6 - size.height, width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
        if Benchmark.isActive {
            Benchmark.conceal(panel)
            panel.orderFrontRegardless()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        button.highlight(true)
        startMonitors()
    }

    var isOpen: Bool { panel?.isVisible == true }

    func close() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        statusItem?.button?.highlight(false)
        stopMonitors()
    }

    private func makePanel() -> MenuPanel {
        let panel = MenuPanel()
        panel.delegate = self
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        let host = NSHostingView(rootView: MenuPanelView(model: model, shelf: ShelfController.shared.model, controller: self))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated {
            // A pop-up (the Timer menu) is ours: keep the panel until it closes.
            if NSApp.windows.contains(where: { $0.isVisible && $0.level == .popUpMenu && $0 !== panel && $0.className.contains("Menu") }) {
                return
            }
            close()
        }
    }

    /// Clicks anywhere else close the panel, as a native menu does.
    private func startMonitors() {
        stopMonitors()
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { _ in
            MainActor.assumeIsolated { MenuPanelController.shared.close() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { event in
            MainActor.assumeIsolated {
                let controller = MenuPanelController.shared
                // The status button toggles by itself; clicks in the panel stay in the panel.
                if event.window !== controller.panel, event.window !== controller.statusItem?.button?.window {
                    controller.close()
                }
            }
            return event
        }) { monitors.append(local) }
    }

    private func stopMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    // MARK: Keyboard

    /// Arrows move the highlight, Return runs it, Escape closes; the shown shortcuts work too.
    private func handleKey(_ event: NSEvent) -> Bool {
        let ids = model.navigable
        switch event.keyCode {
        case 53:   // Escape
            close()
            return true
        case 125, 126:   // ↓ ↑
            guard !ids.isEmpty else { return true }
            let current = model.highlighted.flatMap { ids.firstIndex(of: $0) }
            let next: Int = switch (event.keyCode, current) {
            case (125, nil): 0
            case (126, nil): ids.count - 1
            case (125, let i?): (i + 1) % ids.count
            case (_, let i?): (i - 1 + ids.count) % ids.count
            default: 0
            }
            model.highlighted = ids[next]
            return true
        case 36, 76, 49:   // Return, Enter, Space
            if let id = model.highlighted {
                if id == "header.settings" { run { SettingsWindowController.shared.show() } } else { activate(id) }
            }
            return true
        case 124:   // → opens the Timer submenu
            if model.highlighted == "timer" { showTimerMenu() }
            return true
        default:
            break
        }
        let keys = Self.shortcutString(for: event)
        if let entry = model.entries.first(where: { if case let .shortcut(s) = $0.accessory { s == keys } else { false } }), entry.enabled {
            activate(entry.id)
            return true
        }
        return false
    }

    /// "⇧⌘4" style string for a key event, in the order the design writes them (⌃⌥⇧⌘).
    static func shortcutString(for event: NSEvent) -> String {
        let flags = event.modifierFlags
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + (event.charactersIgnoringModifiers?.uppercased() ?? "")
    }
}

/// Borderless, non-activating, at the pop-up menu level (so a capture waits for it to close).
final class MenuPanel: NSPanel {
    var onKey: (NSEvent) -> Bool = { _ in false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false   // Menu-light/dark: a flat panel with a Line border, no shadow
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if !onKey(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKey(event) || super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { _ = onKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!) }
}
