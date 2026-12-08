// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// Every global shortcut Kappe registers, with the defaults from design/screens/Settings-shortcuts.png.
/// ⇧⌘5 has no row in the design; it opens the capture overlay with the mode toolbar.
public enum KappeShortcut: String, CaseIterable, Sendable {
    case region, window, fullScreen, scrolling, repeatLastRegion
    case captureOverlay
    case pickColour, measure, grabText, pinLastCapture

    /// Rows of the Settings › Shortcuts "Capture" section, in design order.
    public static let captureRows: [KappeShortcut] = [.region, .window, .fullScreen, .scrolling, .repeatLastRegion]
    /// Rows of the "Tools" section, in design order.
    public static let toolRows: [KappeShortcut] = [.pickColour, .measure, .grabText, .pinLastCapture]

    public var title: String {
        switch self {
        case .region: "Region"
        case .window: "Window"
        case .fullScreen: "Full screen"
        case .scrolling: "Scrolling"
        case .repeatLastRegion: "Repeat last region"
        case .captureOverlay: "Capture with toolbar"
        case .pickColour: "Pick colour"
        case .measure: "Measure"
        case .grabText: "Grab text"
        case .pinLastCapture: "Pin last capture"
        }
    }

    public var defaultShortcut: Shortcut {
        let shiftCommand: NSEvent.ModifierFlags = [.shift, .command]
        return switch self {
        case .region: Shortcut(.four, modifiers: shiftCommand)
        case .window: Shortcut(.four, modifiers: [.option, .shift, .command])
        case .fullScreen: Shortcut(.three, modifiers: shiftCommand)
        case .scrolling: Shortcut(.four, modifiers: [.control, .shift, .command])
        case .repeatLastRegion: Shortcut(.r, modifiers: [.option, .shift, .command])
        case .captureOverlay: Shortcut(.five, modifiers: shiftCommand)
        case .pickColour: Shortcut(.c, modifiers: [.option, .command])
        case .measure: Shortcut(.m, modifiers: [.option, .command])
        case .grabText: Shortcut(.t, modifiers: [.option, .command])
        case .pinLastCapture: Shortcut(.p, modifiers: [.option, .command])
        }
    }

    /// False until the feature exists. Such shortcuts are stored and recordable, but never registered, so they
    /// do not take keys from other apps. Every feature exists now (scrolling capture since Phase 12).
    public var isAvailable: Bool { true }
}

// MARK: - Pure rules (tested)

public enum ShortcutRules {
    /// ⇧⌘3, ⇧⌘4 and ⇧⌘5: active only while "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Kappe" is on.
    public static let screenshotKeys: Set<Shortcut> = [
        Shortcut(.three, modifiers: [.shift, .command]),
        Shortcut(.four, modifiers: [.shift, .command]),
        Shortcut(.five, modifiers: [.shift, .command]),
    ]

    public static func isScreenshotKey(_ shortcut: Shortcut) -> Bool {
        screenshotKeys.contains(shortcut)
    }

    /// The other Kappe shortcut that already uses `shortcut`, if any. Recording it for `target` is refused.
    public static func conflict(for shortcut: Shortcut, recording target: KappeShortcut,
                                assignments: [KappeShortcut: Shortcut]) -> KappeShortcut? {
        KappeShortcut.allCases.first { $0 != target && assignments[$0] == shortcut }
    }

    /// A recorded key press needs ⌘, ⌃ or ⌥ (Shift alone would take a typed character), unless it is a function key.
    public static func isUsable(_ shortcut: Shortcut) -> Bool {
        let flags = shortcut.modifiers.intersection([.command, .control, .option])
        if !flags.isEmpty { return true }
        return shortcut.key.isFunctionKey
    }

    /// "⌃⌥⇧⌘" order, then the key, as the design writes it ("⌥⇧⌘4"). Character keys follow the current keyboard layout.
    @MainActor
    public static func display(_ shortcut: Shortcut) -> String {
        shortcut.display(keyName: KeyboardLayout.character(for:))
    }
}
