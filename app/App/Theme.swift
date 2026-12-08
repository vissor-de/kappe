// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Values from design/tokens.json. Do not add values that are not in the tokens.
enum Theme {
    // MARK: Colour (light, dark)
    static let win = dynamic(0xFFFFFF, 0x1F1F21)
    static let bg = dynamic(0xFAF8F7, 0x262628)
    static let s1 = Color(nsColor: NS.s1)
    static let s2 = dynamic(0xECE8E7, 0x3A3A3C)
    static let line = dynamic(0xE6E1DF, 0x3A3A3C)
    static let ink = Color(nsColor: NS.ink)
    static let ink2 = Color(nsColor: NS.ink2)
    static let ink3 = dynamic(0x736E71, 0x8E8E93)
    static let acc = dynamic(0x0B0B0B, 0xF5F5F7)
    static let accInk = dynamic(0xFFFFFF, 0x1C1C1E)
    static let ring = Color(nsColor: NS.ring)
    static let hov = dynamic(0xF1EEED, 0x323234)
    static let danger = dynamic(0xD93A3F, 0xFF6961)
    // Status (same in light and dark)
    static let statusOK = dynamic(0x2FB67C, 0x2FB67C)
    static let statusWaiting = dynamic(0xE9A23B, 0xE9A23B)

    // MARK: Space (4 px base)
    enum Space {
        static let s4: CGFloat = 4
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32
        static let s48: CGFloat = 48
    }

    // MARK: Radius
    enum Radius {
        static let segment: CGFloat = 6
        static let control: CGFloat = 8
        static let thumbnail: CGFloat = 10
        static let card: CGFloat = 12
        static let window: CGFloat = 12
        static let panel: CGFloat = 16
    }

    // MARK: Controls
    enum Control {
        static let height: CGFloat = 32
        static let rowHeight: CGFloat = 30
        static let listRowHeight: CGFloat = 52
        static let segmentHeight: CGFloat = 24
    }

    // MARK: Type: see TextStyle and .textStyle(_:) below.

    // MARK: Icon
    static let iconSize: CGFloat = 16

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: dynamicNS(light, dark))
    }

    fileprivate static func dynamicNS(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }
    }

    /// The same tokens for AppKit views (the Library grid).
    enum NS {
        static let s1 = Theme.dynamicNS(0xF4F1F0, 0x2C2C2E)
        static let ink = Theme.dynamicNS(0x0B0B0B, 0xF5F5F7)
        static let ink2 = Theme.dynamicNS(0x5E595C, 0xAEAEB2)
        static let ring = Theme.dynamicNS(0x0B0B0B, 0xF2C1DD)
    }
}

extension NSColor {
    /// sRGB colour from a 0xRRGGBB value of design/tokens.json.
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Type

/// Type scale from design/tokens.json (font.scale). Geist only, bundled in App/Fonts.
enum TextStyle {
    case display, title, headline, body, callout, caption, micro

    var size: CGFloat {
        switch self {
        case .display: 28
        case .title: 20
        case .headline: 15
        case .body: 13
        case .callout: 12
        case .caption: 11
        case .micro: 10.5
        }
    }

    var lineHeight: CGFloat {
        switch self {
        case .display: 34
        case .title: 26
        case .headline: 20
        case .body: 18
        case .callout: 16
        case .caption: 14
        case .micro: 14
        }
    }

    /// PostScript name of the Geist face for the token weight (400, 500, 600).
    var fontName: String {
        switch self {
        case .display, .title, .headline: "Geist-SemiBold"
        case .callout, .caption: "Geist-Medium"
        case .body, .micro: "Geist-Regular"
        }
    }

    var font: Font { .custom(fontName, fixedSize: size) }

    /// Extra spacing so lines sit at the token line height.
    var lineSpacing: CGFloat {
        guard let ns = NSFont(name: fontName, size: size) else { return 0 }
        let natural = ns.ascender - ns.descender + ns.leading
        return max(0, lineHeight - natural)
    }
}

extension Theme {
    /// Extra spacing so Geist text at `size` sits at the design's `lineHeight`. Geist's own line is 1.3 × its
    /// size (ascender 1005, descender 295 per 1000), not the 1.2 a CSS "normal" guess would give.
    static func lineSpacing(_ lineHeight: CGFloat, size: CGFloat, font: String = "Geist-Regular") -> CGFloat {
        guard let ns = NSFont(name: font, size: size) else { return max(0, lineHeight - size * 1.3) }
        return max(0, lineHeight - (ns.ascender - ns.descender + ns.leading))
    }
}

extension View {
    /// Applies a Geist text style at its token size, weight and line height.
    func textStyle(_ style: TextStyle) -> some View {
        font(style.font).lineSpacing(style.lineSpacing)
    }
}

// MARK: - Icons

/// A Tabler outline icon from Assets.xcassets/Icons, drawn as a template in the current foreground style.
/// Add more with app/scripts/add-icon.sh NAME.
struct Icon: View {
    let name: String
    var size: CGFloat = Theme.iconSize
    /// Read by VoiceOver when the icon itself carries meaning; nil keeps it hidden (the usual case).
    var label: String?

    init(_ name: String, size: CGFloat = Theme.iconSize, label: String? = nil) {
        self.name = name
        self.size = size
        self.label = label
    }

    var body: some View {
        Image("Icons/\(name)")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(label == nil)
            .accessibilityLabel(label ?? "")
    }
}

// MARK: - Buttons

/// Secondary button (design: "Copy", "Change"): Surface fill, Line border, control radius and height.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.custom("Geist-Medium", fixedSize: 13))   // design buttons: 13 / 500, 14 pt sides
            .foregroundStyle(isEnabled ? Theme.ink : Theme.ink3)
            .padding(.horizontal, 14)
            .frame(height: Theme.Control.height)
            .background(shape.fill(configuration.isPressed ? Theme.s2 : Theme.s1))
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
            .contentShape(shape)
    }
}

/// Primary button (design: "Capture", "Connect"): solid Primary fill, On primary text.
/// Disabled: Surface 2 fill with Ink 3 text.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.custom("Geist-Medium", fixedSize: 13))   // design buttons: 13 / 500, 14 pt sides
            .foregroundStyle(isEnabled ? Theme.accInk : Theme.ink3)
            .padding(.horizontal, 14)
            .frame(height: Theme.Control.height)
            .background(shape.fill(isEnabled ? Theme.acc : Theme.s2))
            .contentShape(shape)
    }
}

/// Text-only button (design: "kappe.pro" on About, "Back" in onboarding): Ink text, no fill, 13 / 500, 14 pt sides.
struct PlainLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.custom("Geist-Medium", fixedSize: 13))
            .foregroundStyle(configuration.isPressed ? Theme.ink2 : Theme.ink)
            .padding(.horizontal, 14)
            .frame(height: Theme.Control.height)
            .contentShape(Rectangle())
    }
}
