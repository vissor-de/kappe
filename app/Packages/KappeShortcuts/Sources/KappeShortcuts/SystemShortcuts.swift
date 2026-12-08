// SPDX-License-Identifier: GPL-3.0-or-later

import Carbon.HIToolbox

/// The keyboard shortcuts macOS itself uses (System Settings › Keyboard › Keyboard Shortcuts), read-only.
/// RegisterEventHotKey accepts these without complaint, but macOS keeps them: a Kappe shortcut on one would
/// never fire, so the recorder refuses them.
public enum SystemShortcuts {
    /// Enabled macOS shortcuts.
    public static func enabled() -> [Shortcut] {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let entries = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return Shortcut(carbonKeyCode: code, carbonModifiers: modifiers)
        }
    }

    /// Whether macOS keeps `shortcut` for itself. ⇧⌘3/4/5 are left to the "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Kappe"
    /// switch (its status line says whether macOS still owns them); a bare F12 is ignored, as macOS lists it
    /// without using it.
    public static func isTaken(_ shortcut: Shortcut, enabled: [Shortcut] = enabled()) -> Bool {
        guard !ShortcutRules.isScreenshotKey(shortcut) else { return false }
        if shortcut.key == .f12, shortcut.carbonModifiers == 0 { return false }
        return enabled.contains(shortcut)
    }
}
