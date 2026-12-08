// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCore
import KappeEditor
import SwiftUI

// Reference: design/screens/Editor-light.png, Editor-dark.png (canvas: project/Editor-light.dc.html),
// crop mode: Editor-crop-light.png, Editor-crop-dark.png (project/Editor-crop-light.dc.html).

enum EditorStyle {
    static let headerHeight: CGFloat = 56
    static let railWidth: CGFloat = EditorLayoutMetrics.railWidth
    static let toolButton: CGFloat = 40
    static let toolRadius: CGFloat = 10
    static let toolIcon: CGFloat = 18
    static let inspectorWidth: CGFloat = EditorLayoutMetrics.inspectorWidth
    static let swatch: CGFloat = 28
}

struct EditorView: View {
    let session: EditorSession
    let controller: EditorWindowController

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(session: session, controller: controller)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 0) {
                EditorToolRail(session: session)
                Rectangle().fill(Theme.line).frame(width: 1)
                EditorCanvasColumn(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Theme.line).frame(width: 1)
                EditorInspector(session: session)
            }
        }
        .background(Theme.win)
        .onChange(of: session.model.tool) { old, new in
            if new == .cutout { session.cutout.begin() } else if old == .cutout { session.cutout.end() }
        }
        .onChange(of: session.cutout.detection) { _, detection in
            // Detection ended with nothing while the tool was already open: say why; the tool stays open.
            if detection == .nothing, session.model.tool == .cutout { session.explainNothingToLift() }
        }
        .onChange(of: Settings.shared.clickToCutOut) {
            // Switched off in Settings while cutting out: back to Select. Switched on: detect now.
            if session.model.tool == .cutout, !EditorToolAvailability.isEnabled(.cutout) { session.model.tool = .select }
            session.cutout.detect()
        }
        .ignoresSafeArea()
    }
}

// MARK: - Canvas column

/// The canvas, with the privacy banner above the image when smart redaction found something
/// (Editor-light.png: 24 pt from the top, as wide as the image, 28 pt above it).
private struct EditorCanvasColumn: View {
    let session: EditorSession

    var body: some View {
        let review = session.redaction
        VStack(spacing: 0) {
            if review.showsBanner {
                RedactionBanner(review: review)
                    .frame(maxWidth: max(520, session.imageDisplayWidth))
                    .padding(.top, CanvasMetrics.insets.top)
                    .padding(.horizontal, CanvasMetrics.insets.left)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            EditorCanvasRepresentable(session: session)
                .overlay(alignment: .bottom) {
                    if session.model.tool == .cutout, case .found = session.cutout.detection {
                        CutoutHintBar(cutout: session.cutout)
                            .padding(.horizontal, EditorLayoutMetrics.canvasMargin)
                            .padding(.bottom, EditorLayoutMetrics.canvasBarBottom)
                            .transition(.opacity)
                    }
                }
        }
        .background(Theme.bg)
        .animation(.easeOut(duration: 0.2), value: review.showsBanner)
        .animation(.easeOut(duration: 0.2), value: session.model.tool == .cutout && session.cutout.availability == .found)
    }
}

// MARK: - Header

/// Traffic lights (the window's own), title and meta, undo and redo, zoom, Copy for AI, Done.
private struct EditorHeader: View {
    let session: EditorSession
    let controller: EditorWindowController

    var body: some View {
        let model = session.model
        HStack(spacing: Theme.Space.s16) {
            // Room for the traffic lights (the window's own, placed by EditorWindowController): 3 × 12 pt lights
            // 8 apart after the 20 pt padding, then the title's 8 pt margin.
            Color.clear.frame(width: WindowChrome.TrafficLights.width + 8, height: 1)
            VStack(alignment: .leading, spacing: 1) {
                // Editor-redact / Editor-cutout: an Apple Intelligence title has a 12 pt sparkles icon after it,
                // 6 apart, in the secondary ink.
                HStack(spacing: 6) {
                    Text(session.title)
                        .font(.custom("Geist-SemiBold", fixedSize: 13))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if session.showsAITitle {
                        Icon("sparkles", size: 12, label: "Named by Apple Intelligence")
                            .foregroundStyle(Theme.ink2)
                    }
                }
                Text(session.subtitle)
                    .font(.custom("Geist-Regular", fixedSize: 11))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s16)
            HStack(spacing: 2) {
                HeaderIconButton(icon: "arrow-back-up", label: "Undo", enabled: model.canUndo) { model.undo() }
                HeaderIconButton(icon: "arrow-forward-up", label: "Redo", enabled: model.canRedo) { model.redo() }
            }
            Text(session.zoomText)
                .font(.custom("Geist-Medium", fixedSize: 12))
                .foregroundStyle(Theme.ink2)
                .monospacedDigit()
                .padding(.horizontal, 4)
            Button { session.copyForAI() } label: { IconLabel(title: "Copy for AI", icon: "sparkles") }
                .buttonStyle(EditorSecondaryButtonStyle())
                .help("Copy for AI (⇧⌘C)")
            Button("Done") { controller.done() }
                .buttonStyle(EditorPrimaryButtonStyle())
        }
        .padding(.leading, EditorWindowController.trafficLights.inset)
        .padding(.trailing, 16)
        .frame(height: EditorStyle.headerHeight)
        .background(WindowDragArea())
    }
}

private struct HeaderIconButton: View {
    let icon: String
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(icon, size: 16)
                .foregroundStyle(enabled ? Theme.ink : Theme.ink3)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Editor header buttons: 32 pt high, 14 pt sides, 13 pt medium (Editor-light.png).
struct EditorSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    /// Fills the width it is given (the inspector's stacked buttons); the label still never truncates.
    var fullWidth = false
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.custom("Geist-Medium", fixedSize: 13))
            .foregroundStyle(isEnabled ? Theme.ink : Theme.ink3)
            .padding(.horizontal, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: 32)
            .background(shape.fill(configuration.isPressed ? Theme.s2 : Theme.s1))
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
            .contentShape(shape)
    }
}

struct EditorPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    /// Fills the width it is given (the inspector's stacked buttons); the label still never truncates.
    var fullWidth = false
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.custom("Geist-Medium", fixedSize: 13))
            .foregroundStyle(Theme.accInk)
            .padding(.horizontal, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: 32)
            .background(shape.fill(Theme.acc).opacity(configuration.isPressed ? 0.85 : 1))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(shape)
    }
}

/// The banner's Review: like the secondary button without fill or border (Editor-light.png).
struct EditorGhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .lineLimit(1)
            .fixedSize()   // the button grows to its label; a label is never truncated
            .font(.custom("Geist-Medium", fixedSize: 13))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(shape.fill(configuration.isPressed ? Theme.s2 : .clear))
            .contentShape(shape)
    }
}

// MARK: - Tool rail

private struct EditorToolRail: View {
    let session: EditorSession
    var model: EditorModel { session.model }

    var body: some View {
        VStack(spacing: Theme.Space.s4) {
            ForEach([EditorTool.select, .arrow, .rectangle, .ellipse, .line, .text, .highlighter, .step], id: \.self) { tool in
                button(tool)
            }
            Rectangle().fill(Theme.line).frame(width: 24, height: 1).padding(.vertical, Theme.Space.s8)
            ForEach([EditorTool.blur, .pixelate, .crop, .cutout], id: \.self) { tool in
                button(tool)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Theme.Space.s12)
        .padding(.horizontal, Theme.Space.s8)
        .frame(width: EditorStyle.railWidth)
        .frame(maxHeight: .infinity)
        .background(Theme.win)
    }

    private func button(_ tool: EditorTool) -> some View {
        let selected = model.tool == tool
        let available = EditorToolAvailability.isEnabled(tool)
        // Cut out: dimmed when off in Settings (disabled, as before) or when the image has nothing to lift
        // (a click explains why); its tooltip follows the detection.
        let cutout = tool == .cutout ? session.cutout.availability : nil
        let dimmed = cutout?.isDimmed ?? !available
        let shape = RoundedRectangle(cornerRadius: EditorStyle.toolRadius, style: .continuous)
        return Button { session.select(tool) } label: {
            Icon(Self.icon(tool), size: EditorStyle.toolIcon)
                .foregroundStyle(dimmed ? Theme.ink3 : selected ? Theme.ink : Theme.ink2)
                .frame(width: EditorStyle.toolButton, height: EditorStyle.toolButton)
                .background(shape.fill(selected ? Theme.s2 : .clear))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!(cutout?.takesClicks ?? available))
        .help(cutout?.tooltip(shortcut: tool.key)
              ?? (available ? tool.key.map { "\(tool.title) (\(String($0).uppercased()))" } ?? tool.title
                            : EditorToolAvailability.reason(tool) ?? tool.title))
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func icon(_ tool: EditorTool) -> String {
        switch tool {
        case .select: "pointer"
        case .arrow: "arrow-up-right"
        case .rectangle: "square"
        case .ellipse: "circle"
        case .line: "line"
        case .text: "typography"
        case .highlighter: "highlight"
        case .step: "circle-number-1"
        case .blur: "blur"
        case .pixelate: "grid-dots"
        case .crop: "crop"
        case .cutout: "wand"
        }
    }
}

// MARK: - Inspector

private struct EditorInspector: View {
    let session: EditorSession
    var model: EditorModel { session.model }
    var review: RedactionReview { session.redaction }

    /// A lifted subject: the Layers panel with the Select tool while the subject or nothing is selected.
    private var showsLayers: Bool {
        !model.isCropping && model.tool == .select && !review.showsReview && model.document.lift != nil
            && model.selection.isEmpty
    }

    var body: some View {
        Group {
            if model.isCropping {
                CropInspector(model: model)
            } else if model.tool == .cutout {
                CutoutInspector(session: session, cutout: session.cutout)
            } else if review.showsReview {
                RedactionInspector(review: review)
            } else if showsLayers {
                LayersInspector(session: session)
            } else {
                objectInspector
            }
        }
        // The Layers panel scrolls as a whole when it is taller than the window, padding included.
        .padding(showsLayers ? 0 : 20)
        .frame(width: EditorStyle.inspectorWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.win)
    }

    private var objectInspector: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let kind = model.inspectedKind, kind.hasStrength, let style = model.shownStyle {
                Text(Self.title(kind))
                    .font(.custom("Geist-SemiBold", fixedSize: 15))
                    .foregroundStyle(Theme.ink)
                    .frame(height: 20)
                InspectorGroup("Strength") {
                    InspectorSegmented(options: EffectStrength.allCases.map { ($0, $0.title) },
                                       selection: style.strength) { model.setStrength($0) }
                }
            } else if let kind = model.inspectedKind, let style = model.shownStyle {
                Text(Self.title(kind))
                    .font(.custom("Geist-SemiBold", fixedSize: 15))
                    .foregroundStyle(Theme.ink)
                    .frame(height: 20)
                InspectorGroup("Colour") {
                    HStack(spacing: Theme.Space.s8) {
                        ForEach(PaletteColor.allCases, id: \.self) { color in
                            Swatch(color: color, selected: style.color == color) { model.setColor(color) }
                        }
                    }
                }
                if [.arrow, .line, .rectangle, .ellipse].contains(kind) {
                    InspectorGroup("Width") {
                        InspectorSegmented(options: [(StrokeWidth.thin, "Thin"), (.regular, "Regular"), (.bold, "Bold")],
                                           selection: style.width) { model.setWidth($0) }
                    }
                }
                if kind == .arrow {
                    InspectorGroup("Style") {
                        InspectorSegmented(options: [(ArrowStyle.straight, "Straight"), (.curved, "Curved")],
                                           selection: style.arrowStyle) { model.setArrowStyle($0) }
                    }
                }
                if kind == .text {
                    InspectorGroup("Size") {
                        InspectorSegmented(options: [(TextSize.small, "Small"), (.medium, "Medium"), (.large, "Large")],
                                           selection: style.textSize) { model.setTextSize($0) }
                    }
                }
            } else {
                Text(model.selection.isEmpty ? "Select" : "\(model.selection.count) objects")
                    .font(.custom("Geist-SemiBold", fixedSize: 15))
                    .foregroundStyle(Theme.ink)
                    .frame(height: 20)
            }
            presentation
            // Pinned to the bottom with the design's 22 pt gap above it, not a Spacer (which adds a second gap).
            footnote.frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// Background (switch, then Light, Dark or Wallpaper as in window capture) and Padding None, 32, 64.
    private var presentation: some View {
        let current = model.document.presentation
        return VStack(alignment: .leading, spacing: 14) {
            Text("Presentation")
                .font(.custom("Geist-SemiBold", fixedSize: 15))
                .foregroundStyle(Theme.ink)
                .frame(height: 20)
            HStack(spacing: 12) {
                Text("Background").textStyle(.body).foregroundStyle(Theme.ink)
                Spacer()
                Toggle("Background", isOn: Binding(get: { current.background != .none },
                                                   set: { model.setBackgroundEnabled($0) }))
                    .toggleStyle(KappeToggleStyle())
                    .labelsHidden()
            }
            if current.background != .none {
                InspectorSegmented(options: [PresentationBackground.light, .dark, .wallpaper].map { ($0, $0.title) },
                                   selection: current.background) { model.setBackground($0) }
            }
            InspectorGroup("Padding") {
                InspectorSegmented(options: Presentation.paddingOptions.map { ($0, $0 == 0 ? "None" : "\($0)") },
                                   selection: current.padding) { model.setPadding($0) }
            }
        }
        .padding(.top, 20)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var footnote: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon("shield-check", size: 16)
                .foregroundStyle(Theme.ink2)
                .padding(.top, 1)
            Text("Original kept. Every edit stays editable, even after copying.")
                .font(.custom("Geist-Regular", fixedSize: 12))
                .lineSpacing(Theme.lineSpacing(17, size: 12))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.s1))
    }

    static func title(_ kind: Annotation.Kind) -> String {
        switch kind {
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .highlighter: "Highlight"
        case .step: "Steps"
        case .blur: "Blur"
        case .pixelate: "Pixelate"
        case .solid: "Solid"
        }
    }
}

// MARK: - Crop

/// Crop mode's inspector (Editor-crop-light.png): Aspect presets, the size in pixels, Reset and Apply crop.
private struct CropInspector: View {
    let model: EditorModel

    var body: some View {
        let draft = model.cropDraft ?? model.document.fullPixelRect
        VStack(alignment: .leading, spacing: 20) {
            Text("Crop")
                .font(.custom("Geist-SemiBold", fixedSize: 15))
                .foregroundStyle(Theme.ink)
                .frame(height: 20)
            InspectorGroup("Aspect") {
                InspectorSegmented(options: CropAspect.allCases.map { ($0, $0.title) }, selection: model.cropAspect) {
                    model.setCropAspect($0)
                }
            }
            InspectorGroup("Size in pixels") {
                HStack(spacing: 8) {
                    PixelField(label: "W", value: draft.width) { model.setCropField(.width, $0) }
                    PixelField(label: "H", value: draft.height) { model.setCropField(.height, $0) }
                }
                HStack(spacing: 8) {
                    PixelField(label: "X", value: draft.x) { model.setCropField(.x, $0) }
                    PixelField(label: "Y", value: draft.y) { model.setCropField(.y, $0) }
                }
            }
            HStack(spacing: 8) {
                Button("Reset") { model.resetCrop() }
                    .buttonStyle(EditorSecondaryButtonStyle())
                    .help("The whole image")
                Button { model.applyCrop() } label: { IconLabel(title: "Apply crop", icon: "crop") }
                    .buttonStyle(EditorPrimaryButtonStyle())
                    .help("Apply crop (Return). Escape cancels.")
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

/// A number field of the crop inspector: Surface 1, 1 pt Line border, 8 pt corners, 32 pt high, 10 pt sides;
/// 12 pt Ink 2 label, 13 pt Ink value aligned right. Return or leaving the field applies the value.
private struct PixelField: View {
    let label: String
    let value: Int
    let onCommit: (Int) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            Text(label)
                .font(.custom("Geist-Regular", fixedSize: 12))
                .foregroundStyle(Theme.ink2)
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.custom("Geist-Regular", fixedSize: 13))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focused)
                .onSubmit(commit)
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(shape.fill(Theme.s1))
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
        .onAppear { text = "\(value)" }
        .onChange(of: value) { _, new in text = "\(new)" }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    private func commit() {
        let digits = text.filter(\.isNumber)
        if let number = Int(digits), number != value { onCommit(number) }
        text = "\(value)"
    }
}

/// 12 pt medium Ink 2 label, 10 pt above its control.
struct InspectorGroup<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label)
                .font(.custom("Geist-Medium", fixedSize: 12))
                .foregroundStyle(Theme.ink2)
            content
        }
    }
}

/// Colour swatch: a 28 pt circle; selected has a 2 pt Ink ring around an 18 pt dot,
/// others a 1 pt Line ring around a 26 pt dot.
private struct Swatch: View {
    let color: PaletteColor
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Theme.win)
                Circle().strokeBorder(selected ? Theme.ink : Theme.line, lineWidth: selected ? 2 : 1)
                Circle()
                    .fill(Color(cgColor: color.cgColor()))
                    .frame(width: selected ? 18 : 26, height: selected ? 18 : 26)
            }
            .frame(width: EditorStyle.swatch, height: EditorStyle.swatch)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Colour \(color.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Segmented control of the inspector: Surface 2 track, 9 pt radius, 3 pt inset, 2 pt gaps;
/// 26 pt segments, 6 pt radius, 12 pt medium; selected in the Window colour.
struct InspectorSegmented<Value: Hashable>: View {
    let options: [(Value, String)]
    let selection: Value
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let selected = value == selection
                Button { onSelect(value) } label: {
                    Text(label)
                        .font(.custom("Geist-Medium", fixedSize: 12))
                        .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.win : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.s2))
    }
}

/// Tools that depend on a setting. Cut out is Settings › Intelligence › "Click to cut out". It uses Vision,
/// not Apple Intelligence, so it works on every supported Mac and follows the switch alone.
@MainActor
enum EditorToolAvailability {
    static func isEnabled(_ tool: EditorTool) -> Bool {
        guard tool.isAvailable else { return false }
        if tool == .cutout { return Settings.shared.clickToCutOut }
        return true
    }

    /// The tooltip of a tool that is off.
    static func reason(_ tool: EditorTool) -> String? {
        guard tool == .cutout else { return nil }
        return CutoutAvailability.offMessage
    }
}
