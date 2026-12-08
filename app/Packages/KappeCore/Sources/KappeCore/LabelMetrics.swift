// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreText
import Foundation

/// Text widths in a named font, measured with Core Text the way AppKit and SwiftUI lay the text out.
public enum TextMetrics {
    /// True when `fontName` is installed (registered), not a fallback face.
    public static func isAvailable(_ fontName: String) -> Bool {
        let font = CTFontCreateWithName(fontName as CFString, 12, nil)
        return CTFontCopyPostScriptName(font) as String == fontName
    }

    /// The typographic width of one line, rounded up to whole points.
    public static func width(_ text: String, font fontName: String, size: CGFloat, tracking: CGFloat = 0) -> CGFloat {
        let font = CTFontCreateWithName(fontName as CFString, size, nil)
        var attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font]
        if tracking != 0 { attributes[.init(kCTKernAttributeName as String)] = tracking }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }
}

/// The capture toolbar's mode bar (Capture.png). `CaptureToolbar` in the app draws with these numbers,
/// and the tests check that every label fits at its longest.
public enum CaptureToolbarMetrics {
    public static let font = "Geist-Medium"
    public static let fontSize: CGFloat = 13
    public static let iconSize: CGFloat = 17
    public static let iconGap: CGFloat = 8
    /// Horizontal padding of a button with its label shown (selected), and of an icon-only one.
    public static let labelPadding: CGFloat = 14
    public static let iconPadding: CGFloat = 10
    public static let buttonHeight: CGFloat = 36
    public static let buttonSpacing: CGFloat = 4
    public static let barPadding: CGFloat = 6
    /// The panel's 1 pt border inset (PanelBackground).
    public static let border: CGFloat = 1
    public static let dividerWidth: CGFloat = 1 + 2 * 6
    public static let hint = "Esc to cancel"
    public static let hintFont = "Geist-Regular"
    public static let hintFontSize: CGFloat = 12
    public static let hintPadding: CGFloat = 4 + 10

    public static let modeTitles = ["Region", "Window", "Full screen", "Scrolling", "Timer", "Colour", "Measure", "Grab text"]
    /// What the Timer button shows while a timer is set; "10 s" is the longest.
    public static let timerValues = ["3 s", "5 s", "10 s"]

    public static func labelWidth(_ text: String) -> CGFloat {
        TextMetrics.width(text, font: font, size: fontSize)
    }

    /// A button sized to its content plus the design's padding: icon only, or icon and `label`.
    public static func buttonWidth(label: String?, selected: Bool) -> CGFloat {
        let padding = selected ? labelPadding : iconPadding
        guard let label else { return 2 * padding + iconSize }
        return 2 * padding + iconSize + iconGap + labelWidth(label)
    }

    /// The whole bar with the widest selected mode and the longest timer value.
    public static var widestBarWidth: CGFloat {
        let selected = modeTitles.filter { $0 != "Timer" && $0 != "Window" }
            .map { buttonWidth(label: $0, selected: true) }.max() ?? 0
        let timer = buttonWidth(label: timerValues.map { ($0, labelWidth($0)) }.max { $0.1 < $1.1 }?.0, selected: false)
        let others = CGFloat(modeTitles.count - 2) * buttonWidth(label: nil, selected: false)
        let buttons = selected + timer + others
        let spacing = CGFloat(modeTitles.count + 1) * buttonSpacing   // between buttons, the divider and the hint
        let hintWidth = TextMetrics.width(hint, font: hintFont, size: hintFontSize) + hintPadding
        return 2 * (barPadding + border) + buttons + spacing + dividerWidth + hintWidth
    }
}

/// The menu bar panel's rows (Menu.png). `MenuPanelView` in the app draws with these numbers.
public enum MenuPanelMetrics {
    public static let panelWidth: CGFloat = 312
    /// Panel padding 6 plus its 1 pt border.
    public static let panelInset: CGFloat = 6 + 1
    public static let rowPadding: CGFloat = 10
    public static let iconSize: CGFloat = 16
    public static let gap: CGFloat = 10
    public static let titleFont = "Geist-Regular"
    public static let titleSize: CGFloat = 13
    public static let shortcutFont = "Geist-Regular"
    public static let shortcutSize: CGFloat = 12
    public static let shortcutTracking: CGFloat = 0.02 * 12
    public static let chevronSize: CGFloat = 14

    public static let titles = ["Capture region", "Capture window", "Capture full screen", "Repeat last region",
                                "Scrolling capture", "Timer", "Pick colour", "Measure", "Grab text", "Pin last capture",
                                "Open Library", "Settings", "Quit Kappe"]
    /// The longest shortcut a user can record: all four modifiers and a two-character key.
    public static let longestShortcut = "⌃⌥⇧⌘F12"

    /// Room for a row's title once the icon, the gaps, the padding and its shortcut are taken.
    public static func titleRoom(shortcut: String?) -> CGFloat {
        let accessory = shortcut.map {
            TextMetrics.width($0, font: shortcutFont, size: shortcutSize, tracking: shortcutTracking)
        } ?? chevronSize
        return panelWidth - 2 * panelInset - 2 * rowPadding - iconSize - gap - gap - accessory
    }

    public static func titleWidth(_ title: String) -> CGFloat {
        TextMetrics.width(title, font: titleFont, size: titleSize)
    }
}

/// The key-and-text hint bars of the tools (Tool-measure.png, Tool-colour.png). `HintBar` in the app
/// draws these items with these numbers, and the tests check that each bar fits the smallest display.
public enum HintBarMetrics {
    public typealias Item = (key: String, text: String)

    public static let keyFont = "Geist-Medium"
    public static let keySize: CGFloat = 12
    public static let keyPadding: CGFloat = 6
    public static let textFont = "Geist-Regular"
    public static let textSize: CGFloat = 13
    public static let spacing: CGFloat = 10
    public static let padding: CGFloat = 16
    /// The panel's 1 pt border inset (PanelBackground).
    public static let border: CGFloat = 1

    /// Tool-measure.png, with "⌥ gap between elements" after the hover item.
    public static let measureItems: [Item] = [
        ("Hover", "measure to edges"), ("⌥", "gap between elements"), ("Drag", "custom distance"),
        ("⇧", "snap"), ("Esc", "done"),
    ]

    /// Tool-colour.png, with "⇧ click keep picking" after "Click copy …". `format` is the copied format's title.
    public static func colourItems(format: String) -> [Item] {
        [("Click", "copy \(format)"), ("⇧ click", "keep picking"), ("Space", "switch format"), ("Esc", "done")]
    }

    /// The editor's Cut out bar, at the bottom of the canvas while objects were found.
    public static let cutoutItems: [Item] = [
        ("Hover", "an object"), ("Click", "select"), ("⇧ click", "add"), ("Return", "remove background"), ("Esc", "done"),
    ]
    /// The same items in two rows, for a canvas too narrow for one (the editor at its minimum width).
    public static let cutoutRows: [[Item]] = [Array(cutoutItems.prefix(3)), Array(cutoutItems.dropFirst(3))]
    /// The gap between two rows.
    public static let rowGap: CGFloat = 8

    /// The widest of the bar's rows, as `width(_:)`.
    public static func width(rows: [[Item]]) -> CGFloat { rows.map(width).max() ?? 0 }

    /// The bar's width: padding and border on both sides, every key and text, 10 pt between them.
    public static func width(_ items: [Item]) -> CGFloat {
        let content = items.reduce(CGFloat(0)) {
            $0 + TextMetrics.width($1.key, font: keyFont, size: keySize) + 2 * keyPadding
                + TextMetrics.width($1.text, font: textFont, size: textSize)
        }
        let gaps = CGFloat(max(2 * items.count - 1, 0)) * spacing
        return 2 * (padding + border) + content + gaps
    }
}

/// The editor window's columns (Editor-light.png): tool rail, canvas, inspector, with a 1 pt line between.
/// `EditorView` and `EditorWindowController` use these numbers.
public enum EditorLayoutMetrics {
    public static let minimumWidth: CGFloat = 860
    public static let minimumHeight: CGFloat = 560
    public static let railWidth: CGFloat = 56
    public static let inspectorWidth: CGFloat = 280
    public static let dividers: CGFloat = 2
    /// Space kept between a bar on the canvas and the canvas's edges.
    public static let canvasMargin: CGFloat = 16
    /// The canvas bar's distance from the canvas's bottom edge.
    public static let canvasBarBottom: CGFloat = 20

    /// The canvas column's width in an editor `width` points wide.
    public static func canvasWidth(editorWidth width: CGFloat) -> CGFloat {
        width - railWidth - inspectorWidth - dividers
    }

    /// The canvas at the editor's minimum width (522 pt).
    public static var minimumCanvasWidth: CGFloat { canvasWidth(editorWidth: minimumWidth) }
}
