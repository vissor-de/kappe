// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore

/// Applies the Theme setting (System, Light, Dark) to every Kappe window.
@MainActor
enum Appearance {
    static func apply(_ theme: AppTheme) {
        switch theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
