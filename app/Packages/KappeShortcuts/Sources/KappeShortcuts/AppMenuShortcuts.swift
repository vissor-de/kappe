// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// Key equivalents of Kappe's own menus and windows (they work only while a Kappe window is in front).
/// Chosen so none is one of Kappe's default global shortcuts, a macOS shortcut, or another of these
/// within the same window; `AppMenuShortcutTests` checks it.
public enum AppMenuShortcuts {
    /// One key equivalent: the menu item's key and modifiers, and the same as a `Shortcut` to compare.
    public struct Entry: Sendable, Equatable {
        public let title: String
        public let key: Key
        public let character: String
        public let modifiers: NSEvent.ModifierFlags

        public var shortcut: Shortcut { Shortcut(key, modifiers: modifiers) }

        init(_ title: String, _ key: Key, _ character: String, _ modifiers: NSEvent.ModifierFlags) {
            self.title = title
            self.key = key
            self.character = character
            self.modifiers = modifiers
        }

        public static func == (a: Entry, b: Entry) -> Bool {
            a.title == b.title && a.key == b.key && a.modifiers == b.modifiers
        }
    }

    // The Library's Capture menu.
    public static let edit = Entry("Edit", .e, "e", .command)
    public static let copyForAI = Entry("Copy for AI", .c, "c", [.shift, .command])
    public static let keepAsText = Entry("Keep as Text", .t, "t", [.control, .command])
    public static let addToShelf = Entry("Add to Shelf", .s, "s", [.control, .command])
    public static let pin = Entry("Pin", .p, "p", [.control, .command])
    public static let star = Entry("Star", .d, "d", .command)
    public static let reveal = Entry("Show in Finder", .r, "r", .command)
    public static let moveToTrash = Entry("Move to Trash", .delete, "\u{8}", .command)

    public static let library: [Entry] = [edit, copyForAI, keepAsText, addToShelf, pin, star, reveal, moveToTrash]

    // A pin window.
    public static let pinMoreOpaque = Entry("More Opaque", .upArrow, "\u{F700}", .command)
    public static let pinLessOpaque = Entry("Less Opaque", .downArrow, "\u{F701}", .command)
    public static let pinEdit = Entry("Edit", .e, "e", .command)

    public static let pinWindow: [Entry] = [pinMoreOpaque, pinLessOpaque, pinEdit]

    /// Standard keys the app menus keep for their usual meaning (Edit, File, Window, Kappe menus).
    public static let standard: [Shortcut] = [
        Shortcut(.c, modifiers: .command), Shortcut(.v, modifiers: .command), Shortcut(.x, modifiers: .command),
        Shortcut(.a, modifiers: .command), Shortcut(.z, modifiers: .command), Shortcut(.z, modifiers: [.shift, .command]),
        Shortcut(.w, modifiers: .command), Shortcut(.q, modifiers: .command), Shortcut(.h, modifiers: .command),
        Shortcut(.m, modifiers: .command), Shortcut(.f, modifiers: .command), Shortcut(Key(rawValue: 0x2B), modifiers: .command), // ⌘,
        Shortcut(.h, modifiers: [.option, .command]),
    ]
}
