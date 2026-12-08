// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeShortcuts

/// Kappe lives in the menu bar and has no menus of its own, except while the Library is open: then it is a
/// regular app (Dock icon, ⌘-Tab) with Kappe, File, Edit, Capture and Window menus, so the Library's
/// actions can be found by keyboard and VoiceOver. Capture menu keys: `AppMenuShortcuts.library`.
@MainActor
enum LibraryMenu {
    /// Installs the menus. The regular policy (Dock icon) is set by WindowPresenter, before it activates Kappe.
    /// A benchmark run stays invisible.
    static func install() {
        guard !Benchmark.isActive else { return }
        if NSApp.mainMenu?.item(withTitle: "Capture") == nil { NSApp.mainMenu = make() }
    }

    /// Back to a menu bar app when the Library closes.
    static func remove() {
        guard NSApp.activationPolicy() != .accessory else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    static func make() -> NSMenu {
        let main = NSMenu()

        let app = submenu("Kappe", in: main)
        app.addItem(ClosureMenuItem("About Kappe") { SettingsWindowController.shared.show(tab: .about) })
        app.addItem(.separator())
        app.addItem(ClosureMenuItem("Settings…", key: ",", modifiers: .command) { SettingsWindowController.shared.show() })
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Hide Kappe", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let others = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.option, .command]
        app.addItem(others)
        app.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Quit Kappe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        let file = submenu("File", in: main)
        file.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))

        let edit = submenu("Edit", in: main)
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.shift, .command]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        // Copy and Select All: the text being edited, otherwise the selected captures (LibraryWindow).
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        let capture = submenu("Capture", in: main)
        let entries: [(AppMenuShortcuts.Entry, Selector)] = [
            (AppMenuShortcuts.edit, #selector(LibraryWindow.editCapture(_:))),
            (AppMenuShortcuts.copyForAI, #selector(LibraryWindow.copyCaptureForAI(_:))),
            (AppMenuShortcuts.keepAsText, #selector(LibraryWindow.keepCaptureAsText(_:))),
            (AppMenuShortcuts.addToShelf, #selector(LibraryWindow.addCaptureToShelf(_:))),
            (AppMenuShortcuts.pin, #selector(LibraryWindow.pinCapture(_:))),
            (AppMenuShortcuts.star, #selector(LibraryWindow.starCapture(_:))),
            (AppMenuShortcuts.reveal, #selector(LibraryWindow.revealCapture(_:))),
        ]
        for (entry, action) in entries {
            if entry == AppMenuShortcuts.pin || entry == AppMenuShortcuts.reveal { capture.addItem(.separator()) }
            capture.addItem(item(entry, action))
        }
        capture.addItem(.separator())
        capture.addItem(item(AppMenuShortcuts.moveToTrash, #selector(LibraryWindow.trashCapture(_:))))

        let window = submenu("Window", in: main)
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        window.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenu(_ title: String, in main: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    private static func item(_ entry: AppMenuShortcuts.Entry, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: entry.title, action: action, keyEquivalent: entry.character)
        item.keyEquivalentModifierMask = entry.modifiers
        return item
    }
}

/// The Capture menu's actions and the Edit menu's Copy and Select All, on the selected captures. They reach
/// the window through the responder chain, so a text field being edited keeps Copy and Select All.
extension LibraryWindow {
    private var captureTargets: [UUID] {
        guard let controller, controller.model.filter != .text else { return [] }
        return controller.model.selectedIDs
    }

    @objc func copy(_ sender: Any?) { controller?.copy(captureTargets) }
    @objc override func selectAll(_ sender: Any?) {
        guard let controller, controller.model.filter != .text else { return }
        controller.model.selectAll()
    }
    @objc func editCapture(_ sender: Any?) { captureTargets.forEach { controller?.edit($0) } }
    @objc func copyCaptureForAI(_ sender: Any?) { controller?.copyForAI(captureTargets) }
    @objc func keepCaptureAsText(_ sender: Any?) { controller?.keepAsText(captureTargets) }
    @objc func addCaptureToShelf(_ sender: Any?) { controller?.addToShelf(captureTargets) }
    @objc func pinCapture(_ sender: Any?) { PinController.shared.pin(captureTargets) }
    @objc func starCapture(_ sender: Any?) { controller?.toggleStar(captureTargets) }
    @objc func revealCapture(_ sender: Any?) { controller?.reveal(captureTargets) }
    @objc func trashCapture(_ sender: Any?) { controller?.delete(captureTargets) }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let own: [Selector] = [#selector(copy(_:)), #selector(selectAll(_:)), #selector(editCapture(_:)),
                               #selector(copyCaptureForAI(_:)), #selector(keepCaptureAsText(_:)), #selector(addCaptureToShelf(_:)),
                               #selector(pinCapture(_:)), #selector(starCapture(_:)), #selector(revealCapture(_:)),
                               #selector(trashCapture(_:))]
        guard let action = item.action, own.contains(action) else { return super.validateMenuItem(item) }
        guard let controller else { return false }
        if action == #selector(selectAll(_:)) { return controller.model.filter != .text }
        let ids = captureTargets
        if item.action == #selector(starCapture(_:)) {
            let starred = ids.first.flatMap(controller.model.capture)?.starred ?? false
            item.title = starred ? "Unstar" : AppMenuShortcuts.star.title
        }
        if item.action == #selector(keepCaptureAsText(_:)) { return ids.count == 1 }
        return !ids.isEmpty
    }
}
