// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Whether macOS's own ⇧⌘3, ⇧⌘4 and ⇧⌘5 are still on. Read only: Kappe never writes
/// com.apple.symbolichotkeys (docs/04-decisions.md, decision 10).
public enum NativeScreenshotShortcuts {
    /// AppleSymbolicHotKeys ids: 28 ⇧⌘3 (save picture of screen), 30 ⇧⌘4 (save picture of area),
    /// 184 ⇧⌘5 (screenshot and recording options).
    public static let ids = [28, 30, 184]
    static let domain = "com.apple.symbolichotkeys"
    static let key = "AppleSymbolicHotKeys"

    /// The ids among `ids` that are enabled. A missing entry (or a missing `enabled` flag) means enabled,
    /// as macOS treats it.
    public static func enabledIDs(in hotkeys: [String: Any]?) -> [Int] {
        ids.filter { id in
            guard let entry = hotkeys?[String(id)] as? [String: Any] else { return true }
            switch entry["enabled"] {
            case let value as Bool: return value
            case let value as NSNumber: return value.boolValue
            case let value as String: return value != "0" && value.lowercased() != "false"
            default: return true
            }
        }
    }

    /// True when every one of them is switched off in System Settings.
    public static func allOff(in hotkeys: [String: Any]?) -> Bool {
        enabledIDs(in: hotkeys).isEmpty
    }

    /// Reads the current user's preferences, fresh from disk each time.
    public static func read() -> [String: Any]? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? [String: Any]
    }

    /// The live check: true when macOS still owns at least one of ⇧⌘3, ⇧⌘4, ⇧⌘5.
    public static func nativeStillOn() -> Bool {
        !allOff(in: read())
    }
}
