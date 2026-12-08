// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Colours of Shelf.png (dark) and Shelf-light.png (light). They follow the app appearance.
enum ShelfStyle {
    static let panelFill = dynamic(light: (0xFFFFFF, 0.96), dark: (0x2C2C2E, 0.95))
    static let panelBorder = dynamic(light: (0xE6E1DF, 1), dark: (0xFFFFFF, 0.08))
    static let title = dynamic(light: (0x0B0B0B, 1), dark: (0xF7F4F2, 1))
    static let count = dynamic(light: (0x5E595C, 1), dark: (0xA8A3A6, 1))
    static let buttonFill = dynamic(light: (0xECE8E7, 1), dark: (0x3A3A3C, 1))
    /// Fallback captions (Shelf.png: #AEAEB2); Shelf-light.png shows AI titles in ink, so the
    /// fallback there uses ink2 (#5E595C), the light counterpart of #AEAEB2.
    static let caption = dynamic(light: (0x5E595C, 1), dark: (0xAEAEB2, 1))
    /// Apple Intelligence titles (Shelf-light.png: ink, sparkle included); dark, not designed, uses the
    /// Shelf's dark title colour.
    static let aiCaption = title
    /// Selected tile outline: the ring token (light #0B0B0B, dark #F2C1DD).
    static let ring = dynamic(light: (0x0B0B0B, 1), dark: (0xF2C1DD, 1))
    /// Placeholder under a thumbnail that is still loading (not designed): s1 in light; s2 in dark, where
    /// s1 is the panel's own colour and the tile would vanish.
    static let placeholder = dynamic(light: (0xF4F1F0, 1), dark: (0x3A3A3C, 1))

    // The hover action bar is dark in both designs.
    static let actionBarFill = Color(nsColor: NSColor(hex: 0x2C2C2E)).opacity(0.92)
    static let actionIcon = Color(nsColor: NSColor(hex: 0xF7F4F2))
    static let actionIconDisabled = Color(nsColor: NSColor(hex: 0xA8A3A6))

    static func font(_ weight: String, _ size: CGFloat) -> Font { .custom(weight, fixedSize: size) }

    /// Caption line height: Geist Medium 11.
    static var captionHeight: CGFloat {
        guard let f = NSFont(name: "Geist-Medium", size: 11) else { return 14 }
        return ceil(f.ascender - f.descender + f.leading)
    }

    private static func dynamic(light: (UInt32, CGFloat), dark: (UInt32, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (hex, alpha) = isDark ? dark : light
            return NSColor(hex: hex).withAlphaComponent(alpha)
        })
    }
}
