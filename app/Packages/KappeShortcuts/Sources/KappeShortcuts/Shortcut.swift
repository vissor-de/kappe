// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Observation

/// A physical key, by its Carbon virtual key code (kVK_*). Independent of the keyboard layout: `.a` is the key
/// in the position of A on a US keyboard.
public struct Key: RawRepresentable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let a = Key(rawValue: kVK_ANSI_A), b = Key(rawValue: kVK_ANSI_B), c = Key(rawValue: kVK_ANSI_C)
    public static let d = Key(rawValue: kVK_ANSI_D), e = Key(rawValue: kVK_ANSI_E), f = Key(rawValue: kVK_ANSI_F)
    public static let g = Key(rawValue: kVK_ANSI_G), h = Key(rawValue: kVK_ANSI_H), i = Key(rawValue: kVK_ANSI_I)
    public static let j = Key(rawValue: kVK_ANSI_J), k = Key(rawValue: kVK_ANSI_K), l = Key(rawValue: kVK_ANSI_L)
    public static let m = Key(rawValue: kVK_ANSI_M), n = Key(rawValue: kVK_ANSI_N), o = Key(rawValue: kVK_ANSI_O)
    public static let p = Key(rawValue: kVK_ANSI_P), q = Key(rawValue: kVK_ANSI_Q), r = Key(rawValue: kVK_ANSI_R)
    public static let s = Key(rawValue: kVK_ANSI_S), t = Key(rawValue: kVK_ANSI_T), u = Key(rawValue: kVK_ANSI_U)
    public static let v = Key(rawValue: kVK_ANSI_V), w = Key(rawValue: kVK_ANSI_W), x = Key(rawValue: kVK_ANSI_X)
    public static let y = Key(rawValue: kVK_ANSI_Y), z = Key(rawValue: kVK_ANSI_Z)
    public static let zero = Key(rawValue: kVK_ANSI_0), one = Key(rawValue: kVK_ANSI_1), two = Key(rawValue: kVK_ANSI_2)
    public static let three = Key(rawValue: kVK_ANSI_3), four = Key(rawValue: kVK_ANSI_4), five = Key(rawValue: kVK_ANSI_5)
    public static let six = Key(rawValue: kVK_ANSI_6), seven = Key(rawValue: kVK_ANSI_7), eight = Key(rawValue: kVK_ANSI_8)
    public static let nine = Key(rawValue: kVK_ANSI_9)

    public static let `return` = Key(rawValue: kVK_Return), tab = Key(rawValue: kVK_Tab), space = Key(rawValue: kVK_Space)
    public static let delete = Key(rawValue: kVK_Delete), deleteForward = Key(rawValue: kVK_ForwardDelete)
    public static let escape = Key(rawValue: kVK_Escape), help = Key(rawValue: kVK_Help)
    public static let home = Key(rawValue: kVK_Home), end = Key(rawValue: kVK_End)
    public static let pageUp = Key(rawValue: kVK_PageUp), pageDown = Key(rawValue: kVK_PageDown)
    public static let upArrow = Key(rawValue: kVK_UpArrow), downArrow = Key(rawValue: kVK_DownArrow)
    public static let leftArrow = Key(rawValue: kVK_LeftArrow), rightArrow = Key(rawValue: kVK_RightArrow)

    public static let f1 = Key(rawValue: kVK_F1), f2 = Key(rawValue: kVK_F2), f3 = Key(rawValue: kVK_F3)
    public static let f4 = Key(rawValue: kVK_F4), f5 = Key(rawValue: kVK_F5), f6 = Key(rawValue: kVK_F6)
    public static let f7 = Key(rawValue: kVK_F7), f8 = Key(rawValue: kVK_F8), f9 = Key(rawValue: kVK_F9)
    public static let f10 = Key(rawValue: kVK_F10), f11 = Key(rawValue: kVK_F11), f12 = Key(rawValue: kVK_F12)
    public static let f13 = Key(rawValue: kVK_F13), f14 = Key(rawValue: kVK_F14), f15 = Key(rawValue: kVK_F15)
    public static let f16 = Key(rawValue: kVK_F16), f17 = Key(rawValue: kVK_F17), f18 = Key(rawValue: kVK_F18)
    public static let f19 = Key(rawValue: kVK_F19), f20 = Key(rawValue: kVK_F20)

    /// F1–F20: the only keys a shortcut may use without ⌘, ⌃ or ⌥.
    public static let functionKeys: Set<Key> = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12,
                                                .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20]

    public var isFunctionKey: Bool { Self.functionKeys.contains(self) }

    /// The name of a key that types no character (Return, arrows, F5…), as macOS menus write it; nil for character keys.
    public var specialName: String? { Self.specialNames[rawValue] }

    private static let specialNames: [Int: String] = {
        var names: [Int: String] = [
            kVK_Return: "↩", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_End: "↘", kVK_Escape: "⎋",
            kVK_Help: "?⃝", kVK_Home: "↖", kVK_Space: "Space", kVK_Tab: "⇥", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_UpArrow: "↑", kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_LeftArrow: "←",
            kVK_ANSI_KeypadClear: "☒\u{20e3}", kVK_ANSI_KeypadDecimal: ".\u{20e3}", kVK_ANSI_KeypadDivide: "/\u{20e3}",
            kVK_ANSI_KeypadEnter: "↩\u{20e3}", kVK_ANSI_KeypadEquals: "=\u{20e3}", kVK_ANSI_KeypadMinus: "-\u{20e3}",
            kVK_ANSI_KeypadMultiply: "*\u{20e3}", kVK_ANSI_KeypadPlus: "+\u{20e3}",
        ]
        let fKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                     kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in fKeys.enumerated() { names[code] = "F\(index + 1)" }
        let keypad = [kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                      kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        for (digit, code) in keypad.enumerated() { names[code] = "\(digit)\u{20e3}" }
        return names
    }()

    /// What a character key shows on a US keyboard, used when the current layout cannot translate it.
    static let usNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
        kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`", kVK_ISO_Section: "§",
    ]
}

/// A global shortcut: a key and its modifiers, in Carbon terms (what RegisterEventHotKey takes).
///
/// Codable as `{"carbonKeyCode":N,"carbonModifiers":M}`, the same JSON KeyboardShortcuts stored, so settings
/// written by pre-release builds decode unchanged.
public struct Shortcut: Hashable, Codable, Sendable {
    public let carbonKeyCode: Int
    /// Carbon modifier bits: cmdKey, shiftKey, optionKey, controlKey. Only those four are kept.
    public let carbonModifiers: Int

    static let modifierMask = cmdKey | shiftKey | optionKey | controlKey

    public init(carbonKeyCode: Int, carbonModifiers: Int) {
        self.carbonKeyCode = carbonKeyCode
        self.carbonModifiers = carbonModifiers & Self.modifierMask
    }

    public init(_ key: Key, modifiers: NSEvent.ModifierFlags = []) {
        self.init(carbonKeyCode: key.rawValue, carbonModifiers: Self.carbon(modifiers))
    }

    /// The shortcut a key-down event presses; nil for any other event. Fn is ignored, as before.
    public init?(event: NSEvent) {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        self.init(carbonKeyCode: Int(event.keyCode), carbonModifiers: Self.carbon(event.modifierFlags))
    }

    public var key: Key { Key(rawValue: carbonKeyCode) }

    public var modifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & controlKey != 0 { flags.insert(.control) }
        if carbonModifiers & optionKey != 0 { flags.insert(.option) }
        if carbonModifiers & shiftKey != 0 { flags.insert(.shift) }
        if carbonModifiers & cmdKey != 0 { flags.insert(.command) }
        return flags
    }

    public static func carbon(_ flags: NSEvent.ModifierFlags) -> Int {
        var bits = 0
        if flags.contains(.control) { bits |= controlKey }
        if flags.contains(.option) { bits |= optionKey }
        if flags.contains(.shift) { bits |= shiftKey }
        if flags.contains(.command) { bits |= cmdKey }
        return bits
    }

    /// "⌃⌥⇧⌘" in that order.
    public var modifierSymbols: String {
        var s = ""
        if carbonModifiers & controlKey != 0 { s += "⌃" }
        if carbonModifiers & optionKey != 0 { s += "⌥" }
        if carbonModifiers & shiftKey != 0 { s += "⇧" }
        if carbonModifiers & cmdKey != 0 { s += "⌘" }
        return s
    }

    /// Modifiers, then the key: "⌥⇧⌘4", "⌃F5", "⌘↩", "⌥⌘Space". A character key shows what it types on the current
    /// keyboard layout (uppercased); `keyName` lets tests pass a fixed translation.
    public func display(keyName: (Int) -> String?) -> String {
        let name = key.specialName ?? keyName(carbonKeyCode)?.uppercased() ?? Key.usNames[carbonKeyCode] ?? "?"
        return modifierSymbols + name
    }
}

/// What a key types on the current keyboard layout, through UCKeyTranslate. Text Input Sources must be read on
/// the main thread.
@MainActor
public enum KeyboardLayout {
    public static func character(for keyCode: Int) -> String? {
        _ = KeyboardLayoutChanges.shared.generation   // views showing a shortcut redraw after a layout switch
        if let s = translate(keyCode, source: TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()) { return s }
        // Layouts without Unicode key data (some input methods): the ASCII-capable layout the user has.
        return translate(keyCode, source: TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
    }

    private static func translate(_ keyCode: Int, source: TISInputSource?) -> String? {
        guard let source, let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let string = String(utf16CodeUnits: chars, count: length)
            guard string.count == 1, let scalar = string.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar), !CharacterSet.whitespaces.contains(scalar) else { return nil }
            return string
        }
    }
}

/// Counts keyboard layout switches, so SwiftUI views that show a shortcut read it again (the key under ⌘Z
/// on one layout is ⌘Y on another).
@MainActor
@Observable
public final class KeyboardLayoutChanges {
    public static let shared = KeyboardLayoutChanges()
    public private(set) var generation = 0
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KeyboardLayoutChanges.shared.generation += 1 }
        }
    }
}
