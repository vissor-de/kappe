// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Observation

/// Registers Kappe's global shortcuts and keeps them in step with the settings.
/// Shortcuts on ⇧⌘3/4/5 are active only while `useScreenshotKeys` is on; others always, once set.
/// A combination macOS or another app already holds cannot be registered: it is listed in `unavailable` and
/// tried again whenever the shortcuts are registered anew.
@MainActor
@Observable
public final class Hotkeys {
    public static let shared = Hotkeys()

    /// Shown under a shortcut that could not be registered.
    public static let unavailableMessage = "This combination is used by macOS or another app."

    /// Current assignment of each shortcut (nil: cleared). Observed by Settings and the menu.
    public private(set) var assignments: [KappeShortcut: Shortcut] = [:]
    public private(set) var useScreenshotKeys = true
    /// Shortcuts whose registration failed.
    public private(set) var unavailable: Set<KappeShortcut> = []
    /// True while a shortcut is being recorded: none of Kappe's fire.
    public private(set) var isPaused = false

    @ObservationIgnored private let store: ShortcutStore
    @ObservationIgnored private let registrar: HotkeyRegistrar
    @ObservationIgnored private var handlers: [KappeShortcut: @MainActor () -> Void] = [:]
    @ObservationIgnored private var registered: [KappeShortcut: Shortcut] = [:]
    @ObservationIgnored private var installed = false
    @ObservationIgnored private var menuOpen = false
    @ObservationIgnored private let menuKeys = MenuTrackingKeys()

    public convenience init() {
        self.init(defaults: .standard, registrar: CarbonHotkeyRegistrar())
    }

    public init(defaults: UserDefaults, registrar: HotkeyRegistrar) {
        store = ShortcutStore(defaults: defaults)
        self.registrar = registrar
        store.migrate()
        store.storeDefaults()
        assignments = store.load()
        registrar.onPress = { [weak self] id in self?.fire(id: id) }
    }

    public func shortcut(_ item: KappeShortcut) -> Shortcut? { assignments[item] }

    public func isUnavailable(_ item: KappeShortcut) -> Bool { unavailable.contains(item) }

    /// Adds the actions and registers their shortcuts. Call once at launch.
    public func install(useScreenshotKeys: Bool, handlers: [KappeShortcut: @MainActor () -> Void],
                        watchMenus: Bool = true) {
        guard !installed else { return }
        installed = true
        self.useScreenshotKeys = useScreenshotKeys
        self.handlers = handlers.filter { $0.key.isAvailable }
        if watchMenus {
            menuKeys.onKeyDown = { [weak self] code, flags, isRepeat in
                self?.handleMenuKey(keyCode: code, modifiers: flags, isRepeat: isRepeat) ?? false
            }
            menuKeys.onTrackingChanged = { [weak self] open in self?.setMenuOpen(open) }
            menuKeys.start()
        }
        apply()
    }

    public func setUseScreenshotKeys(_ on: Bool) {
        useScreenshotKeys = on
        apply()
    }

    /// Stores a new shortcut (nil clears it). Returns the shortcut that already uses it, and stores nothing then.
    @discardableResult
    public func set(_ shortcut: Shortcut?, for item: KappeShortcut) -> KappeShortcut? {
        if let shortcut, let other = ShortcutRules.conflict(for: shortcut, recording: item, assignments: assignments) {
            return other
        }
        store.save(shortcut, for: item)
        assignments[item] = shortcut
        unavailable.remove(item)
        apply()
        return nil
    }

    /// While a shortcut is being recorded, none of Kappe's fire: they are unregistered, so the keys reach the recorder.
    public func pauseAll(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        apply()
    }

    /// The shortcuts that should be registered right now.
    func wanted() -> [KappeShortcut: Shortcut] {
        guard installed, !isPaused, !menuOpen else { return [:] }
        var result: [KappeShortcut: Shortcut] = [:]
        for (item, shortcut) in assignments where handlers[item] != nil {
            if ShortcutRules.isScreenshotKey(shortcut), !useScreenshotKeys { continue }
            result[item] = shortcut
        }
        return result
    }

    /// Brings the registrations in line with `wanted()`, one registration per shortcut.
    private func apply() {
        let target = wanted()
        for (item, shortcut) in registered where target[item] != shortcut {
            registrar.unregister(id: Self.id(item))
            registered[item] = nil
        }
        var failed = unavailable
        for (item, shortcut) in target where registered[item] == nil {
            if registrar.register(shortcut, id: Self.id(item)) {
                registered[item] = shortcut
                failed.remove(item)
            } else {
                failed.insert(item)
            }
        }
        // A shortcut no longer registered for a reason of Kappe's own (cleared, gated) is not "unavailable".
        if !isPaused, !menuOpen { failed = failed.filter { target[$0] != nil } }
        if failed != unavailable { unavailable = failed }
    }

    private func setMenuOpen(_ open: Bool) {
        menuOpen = open
        apply()
    }

    /// A key press while a menu tracks: fires the matching shortcut. True when one matched.
    func handleMenuKey(keyCode: Int, modifiers: NSEvent.ModifierFlags, isRepeat: Bool) -> Bool {
        guard menuOpen, installed, !isPaused, !isRepeat else { return false }
        let pressed = Shortcut(carbonKeyCode: keyCode, carbonModifiers: Shortcut.carbon(modifiers))
        let wasOpen = menuOpen
        menuOpen = false
        let active = wanted()
        menuOpen = wasOpen
        guard let item = active.first(where: { $0.value == pressed })?.key else { return false }
        handlers[item]?()
        return true
    }

    private func fire(id: UInt32) {
        guard !isPaused, let item = KappeShortcut.allCases.first(where: { Self.id($0) == id }) else { return }
        handlers[item]?()
    }

    /// A unique EventHotKeyID per action: its position in `allCases`, from 1.
    static func id(_ item: KappeShortcut) -> UInt32 {
        UInt32(KappeShortcut.allCases.firstIndex(of: item)! + 1)
    }
}
