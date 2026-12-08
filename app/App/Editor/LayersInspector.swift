// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCapture
import KappeCore
import KappeEditor
import SwiftUI

// The Layers panel of a lifted subject.
// Reference: design/screens/Cutout-layers-light.png, Cutout-colour-light.png and the -dark ones
// (design/source/Cutout-layers-*.html, Cutout-colour-*.html).

/// Values from Cutout-layers-light.html, in points.
enum LayersMetrics {
    static let rowHeight: CGFloat = 44
    static let rowRadius: CGFloat = 8
    static let rowPadding: CGFloat = 8
    static let rowGap: CGFloat = 4
    static let thumbnail: CGFloat = 28
    static let thumbnailRadius: CGFloat = 6
    static let thumbnailIcon: CGFloat = 14
    /// The subject's thumbnail: 4 pt checks (the design's 8 px pattern holds two).
    static let thumbnailCheck: CGFloat = 4
    static let thumbnailInset: CGFloat = 3
    static let textGap: CGFloat = 10
    static let eye: CGFloat = 15
    /// Colour: 24 pt swatches, 6 pt corners, in 30 pt cells 6 pt apart; the selected cell's ring is 1.5 pt.
    static let swatch: CGFloat = 24
    static let swatchRadius: CGFloat = 6
    static let swatchCell: CGFloat = 30
    static let swatchGap: CGFloat = 6
    static let swatchRing: CGFloat = 1.5
    static let swatchRingRadius: CGFloat = 9
    /// Blur: 4 pt track, 16 pt thumb, the value 28 pt wide, 12 pt after the track.
    static let track: CGFloat = 4
    static let thumb: CGFloat = 16
    static let valueWidth: CGFloat = 28
    static let valueGap: CGFloat = 12
}

/// Shown with the Select tool while the document has a lift and the subject or nothing is selected:
/// "Layers", the rows, Background (Original, Blur, Colour) with its amount or colour, then Copy subject only
/// and Save subject as capture at the bottom.
struct LayersInspector: View {
    let session: EditorSession
    private var model: EditorModel { session.model }

    var body: some View {
        if let lift = model.document.lift {
            VStack(alignment: .leading, spacing: 20) {
                Text("Layers")
                    .font(.custom("Geist-SemiBold", fixedSize: 15))
                    .foregroundStyle(Theme.ink)
                    .frame(height: 20)
                layerList(lift)
                    .layoutPriority(1)
                InspectorGroup("Background") {
                    InspectorSegmented(options: [(EditorModel.LiftBackgroundKind.original, "Original"), (.blur, "Blur"),
                                                 (.colour, "Colour")],
                                       selection: kind(lift.background)) { model.setLiftBackgroundKind($0) }
                }
                switch lift.background {
                case .original:
                    EmptyView()
                case .blur(let amount):
                    InspectorGroup("Blur") { BlurAmountSlider(model: model, amount: amount) }
                case .colour(let colour):
                    InspectorGroup("Colour") { colours(selected: colour) }
                }
                VStack(spacing: 8) {
                    Button { session.cutout.copySubject() } label: { IconLabel(title: "Copy subject only", icon: "copy") }
                        .buttonStyle(EditorSecondaryButtonStyle(fullWidth: true))
                    Button { session.saveSubject() } label: { IconLabel(title: "Save subject as capture", icon: "download") }
                        .buttonStyle(EditorSecondaryButtonStyle(fullWidth: true))
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private func kind(_ background: LiftBackground) -> EditorModel.LiftBackgroundKind {
        switch background {
        case .original: .original
        case .blur: .blur
        case .colour: .colour
        }
    }

    // MARK: Rows

    /// As tall as its rows; it scrolls when the panel has less room than that.
    private func layerList(_ lift: SubjectLift) -> some View {
        let rows = LayerList.rows(model.document)
        let height = CGFloat(rows.count) * LayersMetrics.rowHeight + CGFloat(max(0, rows.count - 1)) * LayersMetrics.rowGap
        return ScrollView(.vertical) {
            VStack(spacing: LayersMetrics.rowGap) {
                ForEach(rows) { row in
                    LayerRowView(row: row, selected: isSelected(row), session: session, lift: lift)
                }
            }
        }
        .scrollIndicators(.automatic)
        .frame(minHeight: min(height, LayersMetrics.rowHeight), maxHeight: height)
    }

    private func isSelected(_ row: LayerRow) -> Bool {
        switch row.kind {
        case .subject: model.subjectSelected
        case .object(let id, _): model.selection.contains(id)
        case .background: false
        }
    }

    // MARK: Colour

    private func colours(selected: LiftColour?) -> some View {
        HStack(spacing: LayersMetrics.swatchGap) {
            swatch(nil, selected: selected == nil)
            ForEach(LiftColour.allCases, id: \.self) { colour in
                swatch(colour, selected: selected == colour)
            }
        }
    }

    private func swatch(_ colour: LiftColour?, selected: Bool) -> some View {
        let name = colour?.name ?? "None"
        let shape = RoundedRectangle(cornerRadius: LayersMetrics.swatchRadius, style: .continuous)
        return Button { model.setLiftBackground(.colour(colour)) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: LayersMetrics.swatchRingRadius, style: .continuous)
                    .strokeBorder(selected ? Theme.ring : .clear, lineWidth: LayersMetrics.swatchRing)
                Group {
                    if let colour {
                        shape.fill(Color(cgColor: Self.cgColor(colour.hex)))
                    } else {
                        Checkerboard(size: LayersMetrics.thumbnailCheck).clipShape(shape)
                    }
                }
                .frame(width: LayersMetrics.swatch, height: LayersMetrics.swatch)
                .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
            }
            .frame(width: LayersMetrics.swatchCell, height: LayersMetrics.swatchCell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel("Background colour \(name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func cgColor(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// One row: thumbnail, name over detail, the eye. Clicking selects the object or the subject; the
/// Background row is not selectable. The Subject row's menu has Put Subject Back.
private struct LayerRowView: View {
    let row: LayerRow
    let selected: Bool
    let session: EditorSession
    let lift: SubjectLift
    private var model: EditorModel { session.model }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LayersMetrics.rowRadius, style: .continuous)
        HStack(spacing: LayersMetrics.textGap) {
            thumbnail
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .font(.custom("Geist-Medium", fixedSize: 13))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(row.detail)
                    .font(.custom("Geist-Regular", fixedSize: 11))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { toggleHidden() } label: {
                Icon(row.hidden ? "eye-off" : "eye", size: LayersMetrics.eye)
                    .foregroundStyle(Theme.ink2)
                    .opacity(row.hidden ? 0.5 : 1)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(row.hidden ? "Show \(row.name)" : "Hide \(row.name)")
            .accessibilityLabel(row.hidden ? "Show \(row.name)" : "Hide \(row.name)")
        }
        .padding(.horizontal, LayersMetrics.rowPadding)
        .frame(height: LayersMetrics.rowHeight)
        .background(shape.fill(selected ? Theme.s2 : Theme.s1))
        .contentShape(shape)
        .onTapGesture { select() }
        .contextMenu {
            if row.kind == .subject {
                Button("Put Subject Back") { model.removeLift() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name), \(row.detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func select() {
        switch row.kind {
        case .subject: model.selectSubject()
        case .object(let id, _): model.selection = [id]
        case .background: break
        }
    }

    private func toggleHidden() {
        switch row.kind {
        case .subject: model.setSubjectHidden(!row.hidden)
        case .object(let id, _): model.setHidden(id, !row.hidden)
        case .background: model.setBackgroundHidden(!row.hidden)
        }
    }

    @ViewBuilder private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: LayersMetrics.thumbnailRadius, style: .continuous)
        switch row.kind {
        case .subject:
            SubjectThumbnail(session: session, lift: lift)
                .frame(width: LayersMetrics.thumbnail, height: LayersMetrics.thumbnail)
                .clipShape(shape)
        case .object(_, let kind):
            icon(Self.icon(kind), shape: shape)
        case .background:
            icon("photo", shape: shape)
        }
    }

    private func icon(_ name: String, shape: RoundedRectangle) -> some View {
        Icon(name, size: LayersMetrics.thumbnailIcon)
            .foregroundStyle(Theme.ink2)
            .frame(width: LayersMetrics.thumbnail, height: LayersMetrics.thumbnail)
            .background(shape.fill(Theme.s2))
    }

    static func icon(_ kind: Annotation.Kind) -> String {
        switch kind {
        case .arrow: "arrow-up-right"
        case .line: "line"
        case .rectangle: "square"
        case .ellipse: "circle"
        case .text: "typography"
        case .highlighter: "highlight"
        case .step: "circle-number-1"
        case .blur, .pixelate, .solid: "blur"
        }
    }
}

/// The subject on a small checkerboard, rendered off the main thread when its mask changes.
private struct SubjectThumbnail: View {
    let session: EditorSession
    let lift: SubjectLift
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Checkerboard(size: LayersMetrics.thumbnailCheck)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(LayersMetrics.thumbnailInset)
            }
        }
        .task(id: lift.mask) {
            let document = session.model.document, original = FrozenImage(session.original)
            let rendered = await Task.detached(priority: .utility) {
                EditRenderer.subjectImage(document, original: original.image).map(FrozenImage.init)
            }.value
            image = rendered?.image
        }
    }
}

/// Blur: the amount 0…100 on a 4 pt track with a 16 pt thumb, its value on the right. A drag is one undo step.
private struct BlurAmountSlider: View {
    let model: EditorModel
    let amount: Double
    @State private var dragging = false

    var body: some View {
        HStack(spacing: LayersMetrics.valueGap) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let x = width * amount / 100
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.s2).frame(height: LayersMetrics.track)
                    Capsule().fill(Theme.ink).frame(width: max(0, x), height: LayersMetrics.track)
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
                        .frame(width: LayersMetrics.thumb, height: LayersMetrics.thumb)
                        .offset(x: x - LayersMetrics.thumb / 2)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            model.beginGesture()
                        }
                        model.setLiftBlur(Self.amount(at: value.location.x, width: width), live: true)
                    }
                    .onEnded { _ in
                        dragging = false
                        model.endGesture()
                    })
            }
            .frame(height: LayersMetrics.thumb)
            Text("\(Int(amount.rounded()))")
                .font(.custom("Geist-Regular", fixedSize: 12))
                .foregroundStyle(Theme.ink)
                .frame(width: LayersMetrics.valueWidth, alignment: .trailing)
        }
        .accessibilityElement()
        .accessibilityLabel("Blur")
        .accessibilityValue("\(Int(amount.rounded()))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.setLiftBlur(amount + 10, live: false)
            case .decrement: model.setLiftBlur(amount - 10, live: false)
            @unknown default: break
            }
        }
    }

    static func amount(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return (min(max(Double(x / width), 0), 1) * 100).rounded()
    }
}
