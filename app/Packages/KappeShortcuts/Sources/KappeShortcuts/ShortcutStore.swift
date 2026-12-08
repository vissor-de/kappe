// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where Kappe keeps its shortcuts: UserDefaults "shortcuts.<action>".
///
/// - A set shortcut is its JSON (`{"carbonKeyCode":21,"carbonModifiers":768}`) as a string, defaults included:
///   `storeDefaults()` writes every action's default on first launch (and a new action's on the first launch
///   of the version that adds it), so a later change of Kappe's defaults never moves a user's keys.
/// - A cleared shortcut is `false`.
/// - No value: the action's default (only until `storeDefaults()` has run).
///
/// Pre-release builds of Kappe stored them through KeyboardShortcuts under "KeyboardShortcuts_<action>" in the same three forms.
/// `migrate()` copies them once to the new keys; after that the old keys are never read (they stay in place, so
/// an older Kappe started again still finds them).
public struct ShortcutStore {
    public static let migratedKey = "shortcuts.migrated"

    public enum Stored: Equatable, Sendable {
        case shortcut(Shortcut)
        case cleared
        case missing
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public static func key(for item: KappeShortcut) -> String { "shortcuts.\(item.rawValue)" }
    public static func legacyKey(for item: KappeShortcut) -> String { "KeyboardShortcuts_\(item.rawValue)" }

    /// The assignment of every action: stored, or the default when nothing is stored. Cleared actions are absent.
    public func load() -> [KappeShortcut: Shortcut] {
        var result: [KappeShortcut: Shortcut] = [:]
        for item in KappeShortcut.allCases {
            switch Self.decode(defaults.object(forKey: Self.key(for: item))) {
            case let .shortcut(s): result[item] = s
            case .cleared: break
            case .missing: result[item] = item.defaultShortcut
            }
        }
        return result
    }

    /// Stores a new shortcut (the default too, as its value); nil clears it.
    public func save(_ shortcut: Shortcut?, for item: KappeShortcut) {
        let key = Self.key(for: item)
        switch shortcut {
        case nil: defaults.set(false, forKey: key)
        case let s?: defaults.set(Self.encode(s), forKey: key)
        }
    }

    /// Writes the current default of every action that has nothing stored. Returns the actions written.
    @discardableResult
    public func storeDefaults() -> [KappeShortcut] {
        KappeShortcut.allCases.filter { item in
            guard Self.decode(defaults.object(forKey: Self.key(for: item))) == .missing else { return false }
            save(item.defaultShortcut, for: item)
            return true
        }
    }

    /// Copies KeyboardShortcuts' values once. Custom, default and cleared shortcuts carry over as they were.
    /// Returns what was found per action, for the log and the tests; empty when the migration already ran.
    @discardableResult
    public func migrate() -> [KappeShortcut: Stored] {
        guard !defaults.bool(forKey: Self.migratedKey) else { return [:] }
        var found: [KappeShortcut: Stored] = [:]
        for item in KappeShortcut.allCases {
            let old = Self.decode(defaults.object(forKey: Self.legacyKey(for: item)))
            found[item] = old
            // A value already under the new key (written by this version) wins.
            guard defaults.object(forKey: Self.key(for: item)) == nil else { continue }
            switch old {
            case let .shortcut(s): save(s, for: item)
            case .cleared: save(nil, for: item)
            case .missing: break
            }
        }
        defaults.set(true, forKey: Self.migratedKey)
        return found
    }

    static func decode(_ value: Any?) -> Stored {
        guard let value else { return .missing }
        if let flag = value as? Bool { return flag ? .missing : .cleared }
        guard let string = value as? String, let data = string.data(using: .utf8),
              let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) else { return .missing }
        return .shortcut(shortcut)
    }

    static func encode(_ shortcut: Shortcut) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(shortcut)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
