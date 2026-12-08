// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCapture
import KappeCore
import KappeTools
import Observation
import SwiftUI

/// State the toolbar shows. Owned by the capture session.
@MainActor
@Observable
final class CaptureToolbarModel {
    var mode: CaptureMode
    var timer: CaptureTimer = .off
    /// Colour mode: the format a click copies (Space steps through them).
    var colourFormat: ColourFormat = .hex
    /// Region mode with ⌘ held: Capture-element.png's hint bar instead of the modes.
    var elementHint = false
    /// Snapping or measuring between elements needs Accessibility and it is off.
    var accessibilityHint: String?
    @ObservationIgnored var onOpenAccessibility: () -> Void = {}

    @ObservationIgnored var onMode: (CaptureMode) -> Void = { _ in }
    @ObservationIgnored var onTimer: () -> Void = {}

    init(mode: CaptureMode) { self.mode = mode }
}

/// The bottom toolbar: modes (Capture.png) or, in window mode, the background options (Capture-window.png).
struct CaptureToolbar: View {
    let model: CaptureToolbarModel

    var body: some View {
        VStack(spacing: 8) {
            if let text = model.accessibilityHint {
                AccessibilityHint(text: text, open: model.onOpenAccessibility)
            }
            Group {
                if model.mode == .window {
                    WindowOptionsBar()
                } else if model.mode == .colour {
                    ColourHintBar(format: model.colourFormat)
                } else if model.mode == .measure {
                    HintBar(items: HintBarMetrics.measureItems)
                } else if model.elementHint {
                    HintBar(items: [("⌘", "hold to snap to elements"), ("Click", model.mode == .text ? "grab text" : "capture"),
                                    ("Esc", "cancel")])
                } else {
                    ModeBar(model: model)
                }
            }
        }
        .fixedSize()
    }
}

/// Capture.png: gap 4, padding 6, radius 14, 1 px border.
private struct ModeBar: View {
    let model: CaptureToolbarModel

    var body: some View {
        HStack(spacing: CaptureToolbarMetrics.buttonSpacing) {
            ModeButton(title: "Region", icon: "crop", selected: model.mode == .region) { model.onMode(.region) }
            ModeButton(title: "Window", icon: "app-window", selected: false) { model.onMode(.window) }
            ModeButton(title: "Full screen", icon: "device-desktop", selected: model.mode == .fullScreen) { model.onMode(.fullScreen) }
            ModeButton(title: "Scrolling", icon: "arrows-vertical", selected: model.mode == .scrolling) { model.onMode(.scrolling) }
            ModeButton(title: "Timer", icon: "clock-hour-3", selected: false,
                       value: model.timer == .off ? nil : "\(model.timer.seconds) s") { model.onTimer() }
            ModeButton(title: "Colour", icon: "color-picker", selected: model.mode == .colour) { model.onMode(.colour) }
            ModeButton(title: "Measure", icon: "ruler-measure", selected: model.mode == .measure) { model.onMode(.measure) }
            ModeButton(title: "Grab text", icon: "text-recognition", selected: model.mode == .text) { model.onMode(.text) }
            Rectangle().fill(CaptureStyle.divider).frame(width: 1, height: 20).padding(.horizontal, 6)
            Text(CaptureToolbarMetrics.hint)
                .font(.custom(CaptureToolbarMetrics.hintFont, fixedSize: CaptureToolbarMetrics.hintFontSize))
                .fixedSize()
                .foregroundStyle(Color(CaptureStyle.secondary))
                .padding(.leading, 4)
                .padding(.trailing, 10)
        }
        .padding(CaptureToolbarMetrics.barPadding)
        .modifier(PanelBackground(radius: 14))
    }
}

/// The hint bars of Tool-measure.png and Capture-element.png: keys and what they do, as in Tool-colour.png.
/// With several rows (the editor's Cut out bar on a narrow canvas), they sit 8 pt apart, centred.
struct HintBar: View {
    let rows: [[HintBarMetrics.Item]]

    init(items: [HintBarMetrics.Item]) { rows = [items] }
    init(rows: [[HintBarMetrics.Item]]) { self.rows = rows }

    var body: some View {
        VStack(spacing: HintBarMetrics.rowGap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, items in
                HStack(spacing: HintBarMetrics.spacing) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HintKey(text: item.key)
                        HintText(text: item.text)
                    }
                }
            }
        }
        .fixedSize()
        .padding(.vertical, 10)
        .padding(.horizontal, HintBarMetrics.padding)
        .modifier(PanelBackground(radius: 12))
    }
}

struct HintKey: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.custom(CaptureStyle.Weight.medium.rawValue, fixedSize: 12))
            .foregroundStyle(Color(CaptureStyle.text))
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(CaptureStyle.track)))
    }
}

struct HintText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 13))
            .foregroundStyle(Color(CaptureStyle.secondary))
    }
}

/// No design: the hint bar's style with one sentence and a key-styled button that opens
/// Privacy & Security › Accessibility.
private struct AccessibilityHint: View {
    let text: String
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HintText(text: text)
            Button(action: open) { HintKey(text: "Open Settings") }
                .buttonStyle(.plain)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .modifier(PanelBackground(radius: 12))
    }
}

/// Tool-colour.png: "Click copy HEX  ⇧ click keep picking  Space switch format  Esc done", in the
/// hint bar's style (gap 10, padding 10/16, radius 12; keys 12/500 on #3A3A3C, text 13 secondary).
private struct ColourHintBar: View {
    let format: ColourFormat

    var body: some View {
        HintBar(items: HintBarMetrics.colourItems(format: format.title))
    }
}

/// Selected: label shown, light fill. Others: icon only. `value` shows the timer setting.
private struct ModeButton: View {
    let title: String
    let icon: String
    let selected: Bool
    var enabled = true
    var value: String?
    let action: () -> Void

    private var label: String? { selected ? title : value }

    var body: some View {
        Button(action: action) {
            HStack(spacing: CaptureToolbarMetrics.iconGap) {
                Icon(icon, size: CaptureToolbarMetrics.iconSize)
                // Never truncated: the button grows to the label (CaptureToolbarMetrics, LabelFitTests).
                if let label { Text(label).lineLimit(1).fixedSize() }
            }
            .font(.custom(CaptureToolbarMetrics.font, fixedSize: CaptureToolbarMetrics.fontSize))
            .foregroundStyle(Color(selected ? CaptureStyle.ink : enabled ? CaptureStyle.text : CaptureStyle.secondary))
            .padding(.horizontal, selected ? CaptureToolbarMetrics.labelPadding : CaptureToolbarMetrics.iconPadding)
            .frame(minWidth: CaptureToolbarMetrics.buttonWidth(label: label, selected: selected))
            .frame(height: CaptureToolbarMetrics.buttonHeight)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color(CaptureStyle.text) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

/// Capture-window.png: Background None/Light/Dark/Wallpaper, Padding 0/32/64, "Click to capture".
private struct WindowOptionsBar: View {
    @State private var settings = Settings.shared

    var body: some View {
        HStack(spacing: 14) {
            label("Background")
            Segments(options: WindowBackground.allCases, selected: settings.windowBackground,
                     title: { $0.title }) { settings.windowBackground = $0 }
            label("Padding")
            Segments(options: Settings.windowPaddingOptions, selected: settings.windowPadding,
                     title: { "\($0)" }) { settings.windowPadding = $0 }
            Rectangle().fill(CaptureStyle.divider).frame(width: 1, height: 20)
            label("Click to capture").padding(.trailing, 6)
        }
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 10))
        .modifier(PanelBackground(radius: 14))
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 12))
            .foregroundStyle(Color(CaptureStyle.secondary))
    }
}

/// Segmented control of Capture-window.png: track padding 3, radius 9; segments 5/10 padding, radius 6.
private struct Segments<Option: Hashable>: View {
    let options: [Option]
    let selected: Option
    let title: (Option) -> String
    let select: (Option) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isOn = option == selected
                Button { select(option) } label: {
                    Text(title(option))
                        .font(.custom(CaptureStyle.Weight.medium.rawValue, fixedSize: 12))
                        .foregroundStyle(Color(isOn ? CaptureStyle.ink : CaptureStyle.text))
                        .padding(.vertical, 5)
                        .padding(.horizontal, 10)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isOn ? Color(CaptureStyle.text) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(CaptureStyle.track)))
    }
}

/// rgba(44,44,46,.95) with a 1 px white 8% border outside the padding.
struct PanelBackground: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(1)
            .background(shape.fill(Color(CaptureStyle.surface).opacity(CaptureStyle.panelOpacity)))
            .overlay(shape.strokeBorder(CaptureStyle.panelBorder, lineWidth: 1))
    }
}

extension WindowBackground {
    var title: String {
        switch self {
        case .none: "None"
        case .light: "Light"
        case .dark: "Dark"
        case .wallpaper: "Wallpaper"
        }
    }
}
