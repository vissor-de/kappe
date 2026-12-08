// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import os

/// Brings Kappe's standard windows (Library, Settings, editor, onboarding, Screen Recording) to the front.
/// Every place that opens or reopens one goes through `bringToFront`; the decisions are
/// `WindowPresentation.plan(for:)` (KappeCore, unit-tested). The floating panels (menu panel, Shelf, pins,
/// toasts) never come here: they stay non-activating.
@MainActor
enum WindowPresenter {
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "windows")

    /// A window waiting for Kappe to become active, to be made key then.
    private final class Pending {
        weak var window: NSWindow?
        var observer: NSObjectProtocol?
        /// The collection behaviour to put back after a one-off moveToActiveSpace.
        var restoreBehavior: NSWindow.CollectionBehavior?
        var fellBack = false
        let token: UInt64
        init(window: NSWindow, token: UInt64) { self.window = window; self.token = token }
    }

    private static var pending: [ObjectIdentifier: Pending] = [:]
    private static var nextToken: UInt64 = 0

    /// Shows `window` in front of every app, on the display and Space where the user is.
    /// - center: a new window, centred on the display under the pointer.
    /// - regularApp: the window needs Kappe as a regular app (the Library's Dock icon and menus).
    static func bringToFront(_ window: NSWindow, center: Bool = false, regularApp: Bool = false) {
        let pointerScreen = screenUnderPointer()
        let state = WindowPresentation.State(
            concealed: Benchmark.isActive,
            needsRegularPolicy: regularApp,
            policy: NSApp.activationPolicy() == .regular ? .regular : .accessory,
            menuPanelOpen: MenuPanelController.shared.isOpen,
            appActive: NSApp.isActive,
            windowVisible: window.isVisible,
            windowMinimized: window.isMiniaturized,
            windowOnActiveSpace: window.isOnActiveSpace,
            windowOnPointerScreen: pointerScreen == nil || window.screen == pointerScreen,
            center: center
        )
        let plan = WindowPresentation.plan(for: state)

        if plan.concealOnly {
            if plan.placement == .centerOnPointerScreen { window.center() }
            Benchmark.conceal(window)
            window.orderFrontRegardless()
            return
        }
        // 1. Policy before activation, so the activation orders the regular app's windows.
        if plan.setRegularPolicy { NSApp.setActivationPolicy(.regular) }
        // 2. The menu panel goes away (the action ran from it, or a shortcut opened a window over it).
        if plan.closeMenuPanel { MenuPanelController.shared.close() }
        // 3. Cooperative activation (macOS 14+): honoured after the user's input in Kappe; may complete later.
        if plan.activation == .cooperative { NSApp.activate() }

        if plan.deminiaturize { window.deminiaturize(nil) }
        var restoreBehavior: NSWindow.CollectionBehavior?
        switch plan.placement {
        case .keep:
            break
        case .centerOnPointerScreen:
            if let screen = pointerScreen ?? NSScreen.main {
                window.setFrame(WindowPresentation.centered(window.frame, in: screen.visibleFrame), display: false)
            } else {
                window.center()
            }
        case .moveToActiveSpace:
            if !window.collectionBehavior.contains(.moveToActiveSpace) {
                restoreBehavior = window.collectionBehavior
                window.collectionBehavior.insert(.moveToActiveSpace)
            }
        }

        // 4. In front now, even while the activation is still on its way.
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()

        // 5. Key once Kappe is active.
        let key = ObjectIdentifier(window)
        cancel(key)
        nextToken += 1
        let token = nextToken
        let entry = Pending(window: window, token: token)
        entry.restoreBehavior = restoreBehavior
        guard plan.awaitActivation, !NSApp.isActive else {
            finish(entry, waited: false)
            return
        }
        pending[key] = entry
        entry.observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { complete(key, token: token, waited: true) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: WindowPresentation.fallbackDelay)
            guard let entry = pending[key], entry.token == token else { return }
            if !NSApp.isActive {
                // The cooperative request was not honoured yet: ask once more for Kappe and all its windows.
                entry.fellBack = true
                NSRunningApplication.current.activate(options: [.activateAllWindows])
            }
            try? await Task.sleep(for: .seconds(2))
            complete(key, token: token, waited: true)
        }
    }

    /// For a modal panel (open panel, alert) shown with runModal: the menu panel closes and Kappe activates,
    /// so the panel is in front.
    static func activateForModal() {
        guard !Benchmark.isActive else { return }
        MenuPanelController.shared.close()
        if !NSApp.isActive { NSApp.activate() }
    }

    private static func complete(_ key: ObjectIdentifier, token: UInt64, waited: Bool) {
        guard let entry = pending[key], entry.token == token else { return }
        pending[key] = nil
        if let observer = entry.observer { NotificationCenter.default.removeObserver(observer) }
        if let window = entry.window, window.isVisible, !window.isKeyWindow, NSApp.isActive {
            window.makeKeyAndOrderFront(nil)
        }
        finish(entry, waited: waited)
    }

    private static func cancel(_ key: ObjectIdentifier) {
        guard let entry = pending.removeValue(forKey: key) else { return }
        if let observer = entry.observer { NotificationCenter.default.removeObserver(observer) }
        if let behavior = entry.restoreBehavior { entry.window?.collectionBehavior = behavior }
    }

    private static func finish(_ entry: Pending, waited: Bool) {
        guard let window = entry.window else { return }
        if let behavior = entry.restoreBehavior { window.collectionBehavior = behavior }
        let name = window.identifier?.rawValue ?? String(describing: type(of: window))
        log.debug("""
            Front \(name, privacy: .public): active \(NSApp.isActive, privacy: .public), \
            key \(window.isKeyWindow, privacy: .public), waited \(waited, privacy: .public), \
            fallback \(entry.fellBack, privacy: .public)
            """)
    }

    /// The display under the pointer: where the user is.
    private static func screenUnderPointer() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }
}
