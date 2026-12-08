// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Testing
@testable import KappeShortcuts

@Suite struct AppMenuShortcutTests {
    /// macOS's own ⌃⌘ keys: lock screen, full screen, look up, emoji.
    private let macOS: [Shortcut] = [
        Shortcut(.q, modifiers: [.control, .command]), Shortcut(.f, modifiers: [.control, .command]),
        Shortcut(.d, modifiers: [.control, .command]), Shortcut(.space, modifiers: [.control, .command]),
    ]

    @Test func libraryKeysDoNotConflict() {
        let keys = AppMenuShortcuts.library.map(\.shortcut)
        #expect(Set(keys).count == keys.count)
        let defaults = KappeShortcut.allCases.map(\.defaultShortcut)
        for entry in AppMenuShortcuts.library {
            #expect(!defaults.contains(entry.shortcut), "\(entry.title) is a default global shortcut")
            #expect(!AppMenuShortcuts.standard.contains(entry.shortcut), "\(entry.title) takes a standard menu key")
            #expect(!macOS.contains(entry.shortcut), "\(entry.title) is a macOS shortcut")
        }
    }

    @Test func keepAsTextAndAddToShelfHaveKeys() {
        #expect(AppMenuShortcuts.library.contains(AppMenuShortcuts.keepAsText))
        #expect(AppMenuShortcuts.library.contains(AppMenuShortcuts.addToShelf))
        #expect(AppMenuShortcuts.keepAsText.shortcut.modifiers == [.control, .command])
    }

    @Test func pinKeysDoNotConflict() {
        let keys = AppMenuShortcuts.pinWindow.map(\.shortcut)
        #expect(Set(keys).count == keys.count)
        let defaults = KappeShortcut.allCases.map(\.defaultShortcut)
        #expect(keys.allSatisfy { !defaults.contains($0) && !AppMenuShortcuts.standard.contains($0) })
        #expect(AppMenuShortcuts.pinMoreOpaque.shortcut == Shortcut(.upArrow, modifiers: .command))
        #expect(AppMenuShortcuts.pinLessOpaque.shortcut == Shortcut(.downArrow, modifiers: .command))
    }
}
