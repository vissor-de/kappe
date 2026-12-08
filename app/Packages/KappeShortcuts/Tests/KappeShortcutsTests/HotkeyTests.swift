// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import KappeShortcuts

/// A fixed US translation, so the display tests do not depend on the Mac's keyboard layout.
private func us(_ code: Int) -> String? { Key.usNames[code] }

@Suite struct ShortcutDisplayTests {
    @Test func modifiersInControlOptionShiftCommandOrder() {
        let all = Shortcut(.k, modifiers: [.command, .shift, .option, .control])
        #expect(all.display(keyName: us) == "⌃⌥⇧⌘K")
        #expect(Shortcut(.four, modifiers: [.command, .shift]).display(keyName: us) == "⇧⌘4")
        #expect(Shortcut(.r, modifiers: [.shift, .option, .command]).display(keyName: us) == "⌥⇧⌘R")
        #expect(Shortcut(.c, modifiers: [.command, .control]).display(keyName: us) == "⌃⌘C")
    }

    @Test func functionKeysByName() {
        #expect(Shortcut(.f5).display(keyName: us) == "F5")
        #expect(Shortcut(.f12, modifiers: [.control]).display(keyName: us) == "⌃F12")
        #expect(Shortcut(.f20, modifiers: [.option, .command]).display(keyName: us) == "⌥⌘F20")
        // A function key is named even when the layout would translate something.
        #expect(Shortcut(.f1).display(keyName: { _ in "x" }) == "F1")
    }

    @Test func arrowsAndOtherNamedKeys() {
        #expect(Shortcut(.upArrow, modifiers: [.command]).display(keyName: us) == "⌘↑")
        #expect(Shortcut(.downArrow, modifiers: [.command]).display(keyName: us) == "⌘↓")
        #expect(Shortcut(.leftArrow, modifiers: [.option]).display(keyName: us) == "⌥←")
        #expect(Shortcut(.rightArrow, modifiers: [.option]).display(keyName: us) == "⌥→")
        #expect(Shortcut(.return, modifiers: [.command]).display(keyName: us) == "⌘↩")
        #expect(Shortcut(.space, modifiers: [.option, .command]).display(keyName: us) == "⌥⌘Space")
        #expect(Shortcut(.escape, modifiers: [.command]).display(keyName: us) == "⌘⎋")
        #expect(Shortcut(.tab, modifiers: [.control]).display(keyName: us) == "⌃⇥")
        #expect(Shortcut(.delete, modifiers: [.command]).display(keyName: us) == "⌘⌫")
    }

    @Test func characterKeysFollowTheLayout() {
        // On a German layout the key in the position of Y types Z.
        #expect(Shortcut(.y, modifiers: [.command]).display(keyName: { $0 == kVK_ANSI_Y ? "z" : nil }) == "⌘Z")
        // Untranslatable: the US name.
        #expect(Shortcut(.y, modifiers: [.command]).display(keyName: { _ in nil }) == "⌘Y")
    }

    @MainActor @Test func liveLayoutKeepsDigitsAndSymbols() {
        #expect(ShortcutRules.display(KappeShortcut.region.defaultShortcut) == "⇧⌘4")
        #expect(ShortcutRules.display(Shortcut(.f5)) == "F5")
    }
}

@Suite struct ShortcutCodingTests {
    @Test func codableRoundTrip() throws {
        for item in KappeShortcut.allCases {
            let data = try JSONEncoder().encode(item.defaultShortcut)
            #expect(try JSONDecoder().decode(Shortcut.self, from: data) == item.defaultShortcut)
        }
        let custom = Shortcut(.f7, modifiers: [.control, .option])
        #expect(try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(custom)) == custom)
    }

    @Test func sameJSONAsKeyboardShortcuts() throws {
        let json = #"{"carbonKeyCode":21,"carbonModifiers":768}"#
        let decoded = try JSONDecoder().decode(Shortcut.self, from: Data(json.utf8))
        #expect(decoded == KappeShortcut.region.defaultShortcut)   // kVK_ANSI_4, shift + cmd
        #expect(ShortcutStore.encode(decoded) == json)
    }

    @Test func modifiersConvertBothWays() {
        let flags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        #expect(Shortcut(.a, modifiers: flags).modifiers == flags)
        #expect(Shortcut(carbonKeyCode: kVK_ANSI_A, carbonModifiers: cmdKey | alphaLock).carbonModifiers == cmdKey)
    }
}

@Suite struct ShortcutMigrationTests {
    private func freshDefaults() -> UserDefaults {
        let name = "kappe.shortcuts.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func customClearedAndDefaultSurvive() {
        let defaults = freshDefaults()
        // What KeyboardShortcuts 3.1 left: every default written on first launch, then the user's changes.
        for item in KappeShortcut.allCases {
            defaults.set(ShortcutStore.encode(item.defaultShortcut), forKey: ShortcutStore.legacyKey(for: item))
        }
        let custom = Shortcut(.k, modifiers: [.control, .option, .command])
        defaults.set(#"{"carbonKeyCode":40,"carbonModifiers":6400}"#, forKey: "KeyboardShortcuts_measure")
        defaults.set(false, forKey: "KeyboardShortcuts_grabText")
        defaults.removeObject(forKey: "KeyboardShortcuts_pinLastCapture")

        let store = ShortcutStore(defaults: defaults)
        let found = store.migrate()
        #expect(found[.measure] == .shortcut(custom))
        #expect(found[.grabText] == .cleared)
        #expect(found[.pinLastCapture] == .missing)

        let loaded = store.load()
        #expect(loaded[.measure] == custom)
        #expect(loaded[.grabText] == nil)
        #expect(loaded[.pinLastCapture] == KappeShortcut.pinLastCapture.defaultShortcut)
        #expect(loaded[.region] == KappeShortcut.region.defaultShortcut)
        // Defaults found are stored as their value; a cleared one stays cleared.
        #expect(defaults.string(forKey: "shortcuts.region") == ShortcutStore.encode(KappeShortcut.region.defaultShortcut))
        #expect(defaults.object(forKey: "shortcuts.grabText") as? Bool == false)
        #expect(defaults.object(forKey: "shortcuts.pinLastCapture") == nil)   // nothing found: storeDefaults fills it
        #expect(store.storeDefaults() == [.pinLastCapture])
    }

    @Test func runsOnceThenIgnoresTheOldKeys() {
        let defaults = freshDefaults()
        defaults.set(false, forKey: "KeyboardShortcuts_region")
        let store = ShortcutStore(defaults: defaults)
        store.migrate()
        #expect(store.load()[.region] == nil)
        store.save(KappeShortcut.region.defaultShortcut, for: .region)
        defaults.set(false, forKey: "KeyboardShortcuts_window")   // written by an old Kappe after the update
        #expect(store.migrate().isEmpty)
        #expect(store.load()[.region] == KappeShortcut.region.defaultShortcut)
        #expect(store.load()[.window] == KappeShortcut.window.defaultShortcut)
    }

    /// First launch writes every default, so a later Kappe with other defaults keeps this user's keys.
    @MainActor @Test func firstLaunchStoresTheDefaultsExplicitly() {
        let defaults = freshDefaults()
        _ = Hotkeys(defaults: defaults, registrar: FakeRegistrar())
        for item in KappeShortcut.allCases {
            #expect(defaults.string(forKey: ShortcutStore.key(for: item)) == ShortcutStore.encode(item.defaultShortcut))
        }
        // A cleared shortcut is not brought back, and a second launch writes nothing.
        let store = ShortcutStore(defaults: defaults)
        store.save(nil, for: .measure)
        #expect(store.storeDefaults().isEmpty)
        #expect(store.load()[.measure] == nil)
        // Saving the default keeps it as a value too.
        store.save(KappeShortcut.region.defaultShortcut, for: .region)
        #expect(defaults.string(forKey: "shortcuts.region") != nil)
    }

    @Test func nothingStoredGivesTheDefaults() {
        let store = ShortcutStore(defaults: freshDefaults())
        store.migrate()
        let loaded = store.load()
        for item in KappeShortcut.allCases { #expect(loaded[item] == item.defaultShortcut) }
    }
}

/// Records registrations; combinations in `taken` fail as if macOS or another app held them.
@MainActor
final class FakeRegistrar: HotkeyRegistrar {
    var onPress: ((UInt32) -> Void)?
    var taken: Set<Shortcut> = []
    private(set) var active: [UInt32: Shortcut] = [:]

    func register(_ shortcut: Shortcut, id: UInt32) -> Bool {
        guard !taken.contains(shortcut) else { return false }
        active[id] = shortcut
        return true
    }

    func unregister(id: UInt32) { active[id] = nil }

    func press(_ shortcut: Shortcut) {
        if let id = active.first(where: { $0.value == shortcut })?.key { onPress?(id) }
    }
}

@MainActor
@Suite struct HotkeyCenterTests {
    private func make(useScreenshotKeys: Bool = true, taken: Set<Shortcut> = [])
        -> (Hotkeys, FakeRegistrar, Box) {
        let name = "kappe.hotkeys.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let registrar = FakeRegistrar()
        registrar.taken = taken
        let hotkeys = Hotkeys(defaults: defaults, registrar: registrar)
        let fired = Box()
        var handlers: [KappeShortcut: @MainActor () -> Void] = [:]
        for item in KappeShortcut.allCases { handlers[item] = { fired.items.append(item) } }
        hotkeys.install(useScreenshotKeys: useScreenshotKeys, handlers: handlers, watchMenus: false)
        return (hotkeys, registrar, fired)
    }

    final class Box { var items: [KappeShortcut] = [] }

    @Test func registersOncePerShortcutWithUniqueIDs() {
        let (hotkeys, registrar, fired) = make()
        #expect(registrar.active.count == KappeShortcut.allCases.count)
        #expect(Set(registrar.active.keys).count == KappeShortcut.allCases.count)
        registrar.press(KappeShortcut.measure.defaultShortcut)
        #expect(fired.items == [.measure])
        withExtendedLifetime(hotkeys) {}
    }

    @Test func screenshotKeysFollowTheToggle() {
        let (hotkeys, registrar, _) = make(useScreenshotKeys: false)
        #expect(!registrar.active.values.contains(where: ShortcutRules.isScreenshotKey))
        #expect(registrar.active.count == KappeShortcut.allCases.count - 3)
        hotkeys.setUseScreenshotKeys(true)
        #expect(registrar.active.count == KappeShortcut.allCases.count)
        #expect(hotkeys.unavailable.isEmpty)
    }

    @Test func registrationFailureMarksTheShortcutUnavailable() {
        let pick = KappeShortcut.pickColour.defaultShortcut
        let (hotkeys, registrar, fired) = make(taken: [pick])
        #expect(hotkeys.unavailable == [.pickColour])
        #expect(hotkeys.isUnavailable(.pickColour) && !hotkeys.isUnavailable(.measure))
        #expect(Hotkeys.unavailableMessage == "This combination is used by macOS or another app.")
        // Still the assignment, shown in its row with the message.
        #expect(hotkeys.shortcut(.pickColour) == pick)
        registrar.press(pick)
        #expect(fired.items.isEmpty)

        // Another combination that is free clears the mark.
        #expect(hotkeys.set(Shortcut(.k, modifiers: [.option, .command]), for: .pickColour) == nil)
        #expect(hotkeys.unavailable.isEmpty)
        // Recording a taken one marks it again; clearing it is not "unavailable".
        hotkeys.set(pick, for: .pickColour)
        #expect(hotkeys.unavailable == [.pickColour])
        hotkeys.set(nil, for: .pickColour)
        #expect(hotkeys.unavailable.isEmpty)
    }

    @Test func conflictIsRefusedAndNothingStored() {
        let (hotkeys, _, _) = make()
        let regionKeys = KappeShortcut.region.defaultShortcut
        #expect(hotkeys.set(regionKeys, for: .measure) == .region)
        #expect(hotkeys.shortcut(.measure) == KappeShortcut.measure.defaultShortcut)
    }

    @Test func pausedWhileRecording() {
        let (hotkeys, registrar, fired) = make()
        hotkeys.pauseAll(true)
        #expect(registrar.active.isEmpty)
        #expect(hotkeys.unavailable.isEmpty)
        registrar.press(KappeShortcut.measure.defaultShortcut)
        #expect(fired.items.isEmpty)
        hotkeys.pauseAll(false)
        #expect(registrar.active.count == KappeShortcut.allCases.count)
        registrar.press(KappeShortcut.measure.defaultShortcut)
        #expect(fired.items == [.measure])
    }

    @Test func clearedShortcutIsUnregisteredAndSurvivesReload() {
        let name = "kappe.hotkeys.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let first = Hotkeys(defaults: defaults, registrar: FakeRegistrar())
        first.set(nil, for: .grabText)
        first.set(Shortcut(.f6), for: .measure)
        let again = Hotkeys(defaults: defaults, registrar: FakeRegistrar())
        #expect(again.shortcut(.grabText) == nil)
        #expect(again.shortcut(.measure) == Shortcut(.f6))
    }
}

@Suite struct SystemShortcutTests {
    let spotlight = Shortcut(.space, modifiers: [.command])

    @Test func macOSShortcutsAreRefused() {
        #expect(SystemShortcuts.isTaken(spotlight, enabled: [spotlight]))
        #expect(!SystemShortcuts.isTaken(Shortcut(.k, modifiers: [.control, .option, .command]), enabled: [spotlight]))
    }

    @Test func screenshotKeysAndBareF12AreLeftAlone() {
        let region = KappeShortcut.region.defaultShortcut
        #expect(!SystemShortcuts.isTaken(region, enabled: [region]))
        #expect(!SystemShortcuts.isTaken(Shortcut(.f12), enabled: [Shortcut(.f12)]))
    }

    @MainActor @Test func readsTheSystemListWithoutChangingIt() {
        _ = SystemShortcuts.enabled()   // read-only; may be empty in a test process
    }
}
