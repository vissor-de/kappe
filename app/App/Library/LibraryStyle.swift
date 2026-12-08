// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Library values from design/screens/Library-*.png (canvas source), on top of Theme's tokens.
enum LibraryStyle {
    // Window (Library-light.png is 1280 × 800).
    static let windowSize = CGSize(width: 1280, height: 800)
    /// Sidebar + toolbar that still fits (title, 160 pt search, view switch, Capture) + detail pane;
    /// the grid then has 452 pt, two columns of 218 pt.
    static let minimumSize = CGSize(width: 1060, height: 600)

    // Sidebar
    static let sidebarWidth: CGFloat = 240        // including its 1 pt right border
    static let sidebarRowRadius: CGFloat = 7
    /// Above the traffic lights' row (12 pt high, the lights centred in it), then 20 pt to the first section.
    static let sidebarTopPadding: CGFloat = 18
    // Header
    static let headerHeight: CGFloat = 56          // including its 1 pt bottom border
    static let searchWidth: CGFloat = 300
    static let searchMinWidth: CGFloat = 160
    static let askWidth: CGFloat = 420             // Ask-light.png
    // Grid
    static let tileHeight: CGFloat = 133
    static let rowGap: CGFloat = 20
    static let sectionGap: CGFloat = 32
    // List (Library-list-light.png)
    static let listThumb = CGSize(width: 72, height: 44)
    static let listColumns: (app: CGFloat, size: CGFloat, captured: CGFloat, star: CGFloat) = (110, 120, 140, 32)
    // Detail pane
    static let detailWidth: CGFloat = 320          // including its 1 pt left border
    static let preview = CGSize(width: 280, height: 175)
}

/// Geist at an exact size and weight (the Library designs use weights outside the type scale's pairings).
extension Font {
    static func geist(_ weight: Geist, _ size: CGFloat) -> Font { .custom(weight.rawValue, fixedSize: size) }
}

enum Geist: String {
    case regular = "Geist-Regular", medium = "Geist-Medium", semibold = "Geist-SemiBold"
}

/// Buttons of the Library designs: 32 pt high, 14 pt side padding, radius 8, Geist Medium 13.
struct LibraryButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind = .primary
    /// As wide as its container, the label at the leading edge (Text-light.png's Show capture).
    var fillsWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        let fill: Color = switch kind {
        case .primary: isEnabled ? Theme.acc : Theme.s2
        case .secondary: configuration.isPressed ? Theme.s2 : Theme.s1
        }
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.geist(.medium, 13))
            .foregroundStyle(!isEnabled ? Theme.ink3 : (kind == .primary ? Theme.accInk : Theme.ink))
            .padding(.horizontal, 14)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            .frame(height: Theme.Control.height)
            .background(shape.fill(fill))
            .overlay { if kind == .secondary { shape.strokeBorder(Theme.line, lineWidth: 1) } }
            .opacity(configuration.isPressed && kind == .primary ? 0.85 : 1)
            .contentShape(shape)
    }
}

/// Icon button of the detail pane: 32 × 32, radius 8, Surface fill.
struct LibraryIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .foregroundStyle(isEnabled ? Theme.ink : Theme.ink3)
            .frame(width: Theme.Control.height, height: Theme.Control.height)
            .background(shape.fill(configuration.isPressed ? Theme.s2 : Theme.s1))
            .contentShape(shape)
    }
}

/// Icon and title with the designs' 8 pt gap.
struct LibraryLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            Icon(icon)
            Text(title)
        }
    }
}
