// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCapture
import KappeCore
import KappeEditor
import KappeVision
import Observation
import OSLog
import SwiftUI

// Cut out in the editor.
// Reference: design/screens/Cutout-select-light.png, Cutout-select-dark.png (design/source/Cutout-select-*.html).
// Vision's foreground instance masks (macOS 14), independent of FoundationModels.

/// Values from Cutout-select-light.html, in screen points.
enum CutoutMetrics {
    /// rgba(0,0,0,.45) over the image.
    static let dim = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)
    /// The selected element: 2 pt #FFFFFF outline, 3 pt outside it.
    static let outline: CGFloat = 2
    static let outlineOffset: CGFloat = 3
    static let outlineRadius: CGFloat = 6
    /// The selected lifted subject: box 4 pt outside it, 8 pt handles with 2 pt corners.
    static let selectionOffset: CGFloat = 4
    static let handleSize: CGFloat = 8
    static let handleRadius: CGFloat = 2
    /// "Subject, 300 × 488": 11 pt medium #F7F4F2 on #2C2C2E, 8 pt sides, 22 pt high, 6 pt corners
    /// (where it goes: CutoutBarLayout).
    static let labelFont: CGFloat = 11
    static let labelPadding: CGFloat = 8
    static let labelHeight: CGFloat = 22
    static let labelRadius: CGFloat = 6
    /// The label and the action bar, in both appearances.
    static let chipFill = Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255)
    static let chipInk = Color(red: 0xF7 / 255, green: 0xF4 / 255, blue: 0xF2 / 255)
    /// Action bar: 4 pt padding, 2 pt gap, 11 pt corners. Buttons 32 pt high, 10 pt sides, 7 pt corners,
    /// 12 pt medium, 15 pt icon 6 pt before the title; the primary one #F7F4F2 with #0B0B0B ink.
    /// The divider: 1 × 18 pt, 18 % white, 4 pt each side.
    static let barPadding: CGFloat = 4
    static let barGap: CGFloat = 2
    static let barRadius: CGFloat = 11
    static let buttonHeight: CGFloat = 32
    static let buttonPadding: CGFloat = 10
    static let buttonRadius: CGFloat = 7
    static let buttonFont: CGFloat = 12
    static let buttonIcon: CGFloat = 15
    static let buttonIconGap: CGFloat = 6
    static let primaryInk = Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0B / 255)
    static let dividerHeight: CGFloat = 18
    static let dividerMargin: CGFloat = 4
    /// Inspector preview: 170 pt high (less only when the editor is too short for it), 12 pt corners,
    /// 8 pt checks of #E6E6E6 on #FFFFFF.
    static let previewHeight: CGFloat = 170
    static let previewMinHeight: CGFloat = 96
    static let previewRadius: CGFloat = 12
    static let previewInset: CGFloat = 15
    static let check: CGFloat = 8
    static let checkDark = Color(red: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE6 / 255)
}

/// Cut out mode of one editor session: the subjects Vision found, the pointer's and the selection.
/// Detection runs once in the background when the editor opens (`detect()`), so the rail button can say
/// whether this image has anything to lift before the user tries it.
@MainActor
@Observable
final class CutoutSession {
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "cutout")

    /// One subject: its soft mask at the original's size and where it is.
    struct Subject {
        let mask: AlphaMask
        let image: CGImage
        /// In the original's pixels.
        let bounds: PixelRect
    }

    /// What detection found in one original; empty `subjects` means nothing to lift.
    struct Found {
        let instances: ForegroundInstances?
        let subjects: [Int: Subject]
    }

    /// Detection results per capture while Kappe runs, reused while the original is unchanged.
    static let cache = CutoutDetectionCache<Found>()

    private(set) var detection: CutoutDetection = .detecting
    private(set) var hovered: Int?
    private(set) var selected: [Int] = []
    /// The cut-out of the selection, for the inspector.
    private(set) var preview: CGImage?
    /// The height of the hint bar along the canvas's bottom while it shows (0 otherwise), so the action bar
    /// stays clear of it.
    var hintBarHeight: CGFloat = 0

    @ObservationIgnored private var instances: ForegroundInstances?
    @ObservationIgnored private(set) var subjects: [Int: Subject] = [:]
    @ObservationIgnored private var detectionTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    private let model: EditorModel
    private let original: CGImage
    private let captureID: UUID

    init(model: EditorModel, original: CGImage, captureID: UUID) {
        self.model = model
        self.original = original
        self.captureID = captureID
    }

    /// The rail button's state: Settings' switch, then what detection found.
    var availability: CutoutAvailability {
        CutoutAvailability(enabled: Settings.shared.clickToCutOut, detection: detection)
    }

    // MARK: Detection

    /// Finds the objects in the original once, in the background: from the cache when this capture's original
    /// was already detected and has not changed, otherwise with Vision. Does nothing while Cut out is off in
    /// Settings (it runs when the switch is turned on) or once started.
    func detect() {
        guard Settings.shared.clickToCutOut, detectionTask == nil, detection == .detecting else { return }
        let frozen = FrozenImage(original), id = captureID
        let started = ContinuousClock.now
        detectionTask = Task {
            let fingerprint = await Task.detached(priority: .utility) { ImageFingerprint.of(frozen.image) }.value
            if let cached = Self.cache.value(for: id, fingerprint: fingerprint) {
                apply(cached)
                Self.log.notice("Cut out: \(cached.subjects.count, privacy: .public) subject(s), from the cache")
                return
            }
            let found = await Task.detached(priority: .utility) { () -> SendableFound in
                SendableFound(found: Self.find(in: frozen.image))
            }.value.found
            guard !Task.isCancelled else { return }
            Self.cache.store(found, for: id, fingerprint: fingerprint)
            apply(found)
            Self.log.notice("Cut out: \(found.subjects.count, privacy: .public) subject(s) in \(CaptureCoordinator.ms(ContinuousClock.now - started), privacy: .public) ms")
        }
    }

    private func apply(_ found: Found) {
        instances = found.instances
        subjects = found.subjects
        detection = CutoutDetection(count: found.subjects.count)
    }

    nonisolated private static func find(in image: CGImage) -> Found {
        do {
            guard let instances = try ForegroundInstances.detect(in: image) else { return Found(instances: nil, subjects: [:]) }
            var subjects: [Int: Subject] = [:]
            for i in instances.instances {
                let m = try instances.mask(for: [i])
                let mask = AlphaMask(width: m.width, height: m.height, values: m.values)
                guard let bounds = mask.bounds(), let image = mask.cgImage else { continue }
                subjects[i] = Subject(mask: mask, image: image, bounds: bounds)
            }
            return Found(instances: subjects.isEmpty ? nil : instances, subjects: subjects)
        } catch {
            log.error("Cut out: \(error.logSummary, privacy: .public)")
            return Found(instances: nil, subjects: [:])
        }
    }

    // MARK: Mode

    /// The tool became Cut out. Detection already ran (or is running) since the editor opened.
    func begin() {
        selected = []
        hovered = nil
        updatePreview()
        detect()
    }

    func end() {
        selected = []
        hovered = nil
        preview = nil
    }

    // MARK: Pointer (image points)

    private func instance(at point: CGPoint) -> Int? {
        let size = model.document.imageSize
        guard case .found = detection, let instances, size.width > 0, size.height > 0 else { return nil }
        let found = instances.instance(at: CGPoint(x: point.x / size.width, y: point.y / size.height))
        return found.flatMap { subjects[$0] != nil ? $0 : nil }
    }

    func hover(at point: CGPoint?) {
        let now = point.flatMap(instance(at:))
        if now != hovered { hovered = now }
    }

    /// Click selects the subject under the pointer; Shift-click adds it (or takes it away). Background clears.
    func click(at point: CGPoint, adding: Bool) {
        guard let hit = instance(at: point) else {
            if !adding { selected = [] }
            updatePreview()
            return
        }
        if adding {
            if let i = selected.firstIndex(of: hit) { selected.remove(at: i) } else { selected.append(hit) }
        } else {
            selected = [hit]
        }
        updatePreview()
    }

    // MARK: Output

    /// The selected subjects' mask at the original's size; nil with nothing selected.
    var selectionMask: AlphaMask? {
        let masks = selected.compactMap { subjects[$0]?.mask }
        guard var mask = masks.first else { return nil }
        for other in masks.dropFirst() { mask = mask.union(other) }
        return mask
    }

    /// The selection's bounds in the original's pixels.
    var selectionBounds: PixelRect? {
        let rects = selected.compactMap { subjects[$0]?.bounds }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { a, b in
            let x0 = min(a.x, b.x), y0 = min(a.y, b.y)
            let x1 = max(a.x + a.width, b.x + b.width), y1 = max(a.y + a.height, b.y + b.height)
            return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
    }

    /// "Subject, 336 × 152" (Vision does not say what a subject is); "2 subjects, …" for more.
    var label: String? {
        guard let b = selectionBounds else { return nil }
        let name = selected.count == 1 ? "Subject" : "\(selected.count) subjects"
        return "\(name), \(b.width) × \(b.height)"
    }

    /// The selection's bounds in image points.
    var selectionRect: CGRect? {
        guard let b = selectionBounds else { return nil }
        let px = CGFloat(max(1, model.document.scale))
        return CGRect(x: CGFloat(b.x) / px, y: CGFloat(b.y) / px, width: CGFloat(b.width) / px, height: CGFloat(b.height) / px)
    }

    /// Copy and Save: always a transparent PNG cropped to the subject, no padding.
    func render() -> CGImage? {
        guard let mask = selectionMask else { return nil }
        return CutoutMath.image(original: original, mask: mask)
    }

    private func updatePreview() {
        previewTask?.cancel()
        guard let mask = selectionMask else {
            preview = nil
            return
        }
        let frozen = FrozenImage(original)
        let sendable = SendableMask(mask: mask)
        previewTask = Task {
            let image = await Task.detached(priority: .userInitiated) {
                CutoutMath.image(original: frozen.image, mask: sendable.mask).map(FrozenImage.init)
            }.value
            guard !Task.isCancelled else { return }
            preview = image?.image
        }
    }

    /// Copy cut-out: PNG on the clipboard.
    func copy() { copy(render()) }

    /// The Layers panel's lifted subject alone (moved or not), as a transparent PNG.
    var subjectImage: CGImage? { EditRenderer.subjectImage(model.document, original: original) }

    /// Copy subject only.
    func copySubject() { copy(subjectImage) }

    private func copy(_ rendered: CGImage?) {
        guard let image = rendered else {
            Self.log.notice("Cut out: Copy without a subject selected")
            CaptureToast.shared.info("Nothing to cut out", detail: "Click a subject first.")
            return
        }
        guard let data = try? EditStorage.encode(image, as: .png, scale: model.document.scale) else {
            Self.log.error("Cut out: encoding the cut-out failed")
            CaptureToast.shared.problem("Couldn’t copy the cut-out")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        pasteboard.writeObjects([item])
    }

    /// Save as capture: a new PNG capture in the Library, same source app, titled "<title> cutout".
    func save(as capture: Capture, title: String, screen: NSScreen?) {
        save(render(), as: capture, title: title, screen: screen)
    }

    /// Save subject as capture: the same with the lifted subject alone.
    func saveSubject(as capture: Capture, title: String, screen: NSScreen?) {
        save(subjectImage, as: capture, title: title, screen: screen)
    }

    private func save(_ rendered: CGImage?, as capture: Capture, title: String, screen: NSScreen?) {
        guard let image = rendered else {
            Self.log.notice("Cut out: Save without a subject selected")
            CaptureToast.shared.info("Nothing to cut out", detail: "Click a subject first.", on: screen)
            return
        }
        let saver = CaptureSaver(fileStore: FileStore(folder: Settings.shared.saveFolder), captureStore: AppServices.captureStore)
        let frozen = FrozenImage(image), scale = model.document.scale
        let source = SourceApp(name: capture.sourceAppName, bundleID: capture.sourceBundleId)
        let newTitle = "\(title) cutout"
        Task {
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    try await saver.save(frozen, scale: scale, format: .png, source: source, capturedAt: Date(), onShelf: false,
                                         title: newTitle)
                }.value
                LibraryServices.shared.captureSaved()   // recognise its text
                let points = CGSize(width: Double(saved.capture.width) / scale, height: Double(saved.capture.height) / scale)
                CaptureToast.shared.show(.saved(copied: false, size: points), on: screen)
                Self.log.notice("Cut out saved as \(saved.capture.relativePath, privacy: .private)")
            } catch {
                Self.log.error("Cut out: saving failed: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.problem("Couldn’t save the cut-out", error, on: screen)
            }
        }
    }

    /// Lift to layer (Return): the selection becomes its own layer over the screenshot as it is (one undo
    /// step), then Select with the subject layer selected.
    func liftToLayer() {
        lift(background: .original, action: "Lift to layer")
    }

    /// Remove background: the same on background None (transparent), then Select with the subject selected.
    func removeBackground() {
        lift(background: .colour(nil), action: "Remove background")
    }

    private func lift(background: LiftBackground, action: String) {
        guard let mask = selectionMask, let cutout = CutoutMask(fullMask: mask) else {
            Self.log.notice("Cut out: \(action, privacy: .public) without a subject selected")
            CaptureToast.shared.info("Nothing to cut out", detail: "Click a subject first.")
            return
        }
        model.setLift(SubjectLift(mask: cutout, background: background))
        model.tool = .select
        model.selectSubject()
    }
}

private struct SendableMask: @unchecked Sendable {
    let mask: AlphaMask
}

/// Detection results cross from the background task once and are only read on the main actor after.
private struct SendableFound: @unchecked Sendable {
    let found: CutoutSession.Found
}

// MARK: - Canvas drawing

/// Cut out mode on the canvas: the whole original dimmed, the hovered and selected subjects undimmed, the
/// selection outlined. Its size label and action bar are views over the canvas (CutoutSelectionOverlay).
/// The context is the canvas view's (flipped, image points, the whole image from 0, 0); `s` is points per
/// screen point.
@MainActor
enum CutoutCanvas {
    static func draw(_ cutout: CutoutSession, original: CGImage, imageSize: CGSize, pixelScale: CGFloat, scale s: CGFloat,
                     in ctx: CGContext) {
        let full = CGRect(origin: .zero, size: imageSize)
        ctx.setFillColor(CutoutMetrics.dim)
        ctx.fill(full)
        var shown = cutout.selected
        if let hovered = cutout.hovered, !shown.contains(hovered) { shown.append(hovered) }
        for i in shown {
            guard let subject = cutout.subjects[i] else { continue }
            ctx.saveGState()
            // The mask is y-up: flip around the image, clip, flip back.
            let flip = CGAffineTransform(translationX: 0, y: imageSize.height).scaledBy(x: 1, y: -1)
            ctx.concatenate(flip)
            ctx.clip(to: CGRect(origin: .zero, size: imageSize), mask: subject.image)
            ctx.draw(original, in: CGRect(origin: .zero, size: imageSize))
            ctx.restoreGState()
        }
        let rects = cutout.selected.compactMap { cutout.subjects[$0]?.bounds }.map { points($0, pixelScale) }
        let offset = CutoutMetrics.outlineOffset * s, width = CutoutMetrics.outline * s
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(width)
        for r in rects {
            let ring = r.insetBy(dx: -(offset + width / 2), dy: -(offset + width / 2))
            let radius = CutoutMetrics.outlineRadius * s
            ctx.addPath(CGPath(roundedRect: ring, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()
        }
    }

    /// The selected lifted subject (Cutout-layers-light.html): a 1 pt #0B0B0B box 4 pt outside its bounds, and
    /// 8 pt white square handles (2 pt corners, 1 pt #0B0B0B border) centred on its corners and edge midpoints.
    /// `placed` is in the canvas's points; `s` is points per screen point. The handles do nothing yet.
    static func drawSubjectSelection(_ placed: CGRect, scale s: CGFloat, in ctx: CGContext) {
        let ink = CGColor(srgbRed: 0x0B / 255, green: 0x0B / 255, blue: 0x0B / 255, alpha: 1)
        let box = placed.insetBy(dx: -CutoutMetrics.selectionOffset * s, dy: -CutoutMetrics.selectionOffset * s)
        ctx.saveGState()
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(s)
        ctx.stroke(box.insetBy(dx: s / 2, dy: s / 2))
        let size = CutoutMetrics.handleSize * s, radius = CutoutMetrics.handleRadius * s
        for x in [box.minX, box.midX, box.maxX] {
            for y in [box.minY, box.midY, box.maxY] where !(x == box.midX && y == box.midY) {
                let r = CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size).insetBy(dx: s / 2, dy: s / 2)
                let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
                ctx.setFillColor(.white)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    private static func points(_ r: PixelRect, _ px: CGFloat) -> CGRect {
        CGRect(x: CGFloat(r.x) / px, y: CGFloat(r.y) / px, width: CGFloat(r.width) / px, height: CGFloat(r.height) / px)
    }
}

// MARK: - Hint bar

/// The capture overlay's hint bar (Tool-measure.png's style) at the bottom of the canvas while Cut out has
/// objects: "Hover an object  Click select  ⇧ click add  Return lift to layer  Esc done". On a canvas too
/// narrow for one row (the editor near its minimum width) the same items take two rows. It takes no clicks.
/// It reports its height, so the action bar keeps clear of it.
struct CutoutHintBar: View {
    let cutout: CutoutSession

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HintBar(items: HintBarMetrics.cutoutItems)
            HintBar(rows: HintBarMetrics.cutoutRows)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cutout.hintBarHeight = $0 }
        .onDisappear { cutout.hintBarHeight = 0 }
    }
}

// MARK: - Inspector

/// Cutout-select-light.png: "Cut out" with the Apple Intelligence label, the hint, the preview on a
/// checkerboard, "Lift to layer" with what it does, then Lift to layer, Copy cut-out and Save as capture
/// stacked at the bottom. In an editor too short for all of it, the preview gives up height first.
struct CutoutInspector: View {
    let session: EditorSession
    @Bindable var cutout: CutoutSession

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Cut out")
                    .font(.custom("Geist-SemiBold", fixedSize: 15))
                    .foregroundStyle(Theme.ink)
                    .frame(height: 20)
                Spacer(minLength: 8)
                AppleIntelligenceLabel()
            }
            note("Click a subject in the screenshot. Shift-click to add more.")
            preview
                .layoutPriority(1)
            VStack(alignment: .leading, spacing: 8) {
                Text("Lift to layer")
                    .font(.custom("Geist-Medium", fixedSize: 13))
                    .foregroundStyle(Theme.ink)
                note("The subject gets its own layer. Move it, put text behind it, or change the background.")
            }
            VStack(spacing: 8) {
                Button { cutout.liftToLayer() } label: { IconLabel(title: "Lift to layer", icon: "stack-2") }
                    .buttonStyle(EditorPrimaryButtonStyle(fullWidth: true))
                    .help("Lift to layer (Return)")
                Button { cutout.copy() } label: { IconLabel(title: "Copy cut-out", icon: "copy") }
                    .buttonStyle(EditorSecondaryButtonStyle(fullWidth: true))
                Button { session.saveCutout() } label: { IconLabel(title: "Save as capture", icon: "download") }
                    .buttonStyle(EditorSecondaryButtonStyle(fullWidth: true))
            }
            .disabled(cutout.selected.isEmpty)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.custom("Geist-Regular", fixedSize: 12))
            .lineSpacing(Theme.lineSpacing(17, size: 12))
            .foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: CutoutMetrics.previewRadius, style: .continuous)
        return ZStack {
            Checkerboard(size: CutoutMetrics.check)
            if let image = cutout.preview {
                Image(decorative: image, scale: max(1, session.model.document.scale))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: CGFloat(image.width) / max(1, session.model.document.scale),
                           maxHeight: CGFloat(image.height) / max(1, session.model.document.scale))
                    .padding(CutoutMetrics.previewInset)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: CutoutMetrics.previewMinHeight, maxHeight: CutoutMetrics.previewHeight)
        .clipShape(shape)
        .accessibilityElement()
        .accessibilityLabel(cutout.label.map { "Preview: \($0)" } ?? "Preview")
    }
}

/// #E6E6E6 squares on #FFFFFF in a checkerboard, in both appearances (the design's dark file has the same).
struct Checkerboard: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.white))
            let cols = Int((canvasSize.width / size).rounded(.up)), rows = Int((canvasSize.height / size).rounded(.up))
            var path = Path()
            for row in 0..<rows {
                for col in 0..<cols where (row + col) % 2 == 0 {
                    path.addRect(CGRect(x: CGFloat(col) * size, y: CGFloat(row) * size, width: size, height: size))
                }
            }
            context.fill(path, with: .color(CutoutMetrics.checkDark))
        }
    }
}

// MARK: - Size label and action bar

/// "Subject, 300 × 488" under (or over) the selected subject.
struct CutoutSizeLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.custom("Geist-Medium", fixedSize: CutoutMetrics.labelFont))
            .foregroundStyle(CutoutMetrics.chipInk)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, CutoutMetrics.labelPadding)
            .frame(height: CutoutMetrics.labelHeight)
            .background(RoundedRectangle(cornerRadius: CutoutMetrics.labelRadius, style: .continuous).fill(CutoutMetrics.chipFill))
            .accessibilityHidden(true)   // the bar's buttons name the selection's actions; the inspector has the preview
    }
}

/// Cutout-select-light.png, on the canvas: Lift to layer (primary), Remove background, a divider, Copy, Save.
struct CutoutActionBar: View {
    let cutout: CutoutSession
    let session: EditorSession

    var body: some View {
        HStack(spacing: CutoutMetrics.barGap) {
            button("Lift to layer", icon: "stack-2", primary: true) { cutout.liftToLayer() }
                .help("Lift to layer (Return)")
            button("Remove background", icon: "eraser") { cutout.removeBackground() }
            Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(width: 1, height: CutoutMetrics.dividerHeight)
                .padding(.horizontal, CutoutMetrics.dividerMargin)
                .accessibilityHidden(true)
            button("Copy", icon: "copy") { cutout.copy() }
                .help("Copy cut-out")
            button("Save", icon: "download") { session.saveCutout() }
                .help("Save as capture")
        }
        .padding(CutoutMetrics.barPadding)
        .background(RoundedRectangle(cornerRadius: CutoutMetrics.barRadius, style: .continuous).fill(CutoutMetrics.chipFill))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cutout.label ?? "Cut out")
    }

    private func button(_ title: String, icon: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: CutoutMetrics.buttonIconGap) {
                Icon(icon, size: CutoutMetrics.buttonIcon)
                Text(title).lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(CutoutBarButtonStyle(primary: primary))
    }
}

private struct CutoutBarButtonStyle: ButtonStyle {
    let primary: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: CutoutMetrics.buttonRadius, style: .continuous)
        let fill: Color = primary ? CutoutMetrics.chipInk : Color.white.opacity(hovered ? 0.1 : 0)
        configuration.label
            .font(.custom("Geist-Medium", fixedSize: CutoutMetrics.buttonFont))
            .foregroundStyle(primary ? CutoutMetrics.primaryInk : CutoutMetrics.chipInk)
            .padding(.horizontal, CutoutMetrics.buttonPadding)
            .frame(height: CutoutMetrics.buttonHeight)
            .background(shape.fill(fill))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

/// Holds the size label and the action bar over the canvas, in the scroll view's own (unzoomed) space, so
/// they keep their screen size at any zoom while following the subject. Clicks outside the bar fall
/// through to the canvas. EditorScrollView lays it out (`update`) when the view scrolls, zooms or resizes,
/// and when the selection changes.
@MainActor
final class CutoutSelectionOverlay: NSView {
    private let session: EditorSession
    private let label = PassThroughHostingView(rootView: CutoutSizeLabel(text: ""))
    private let bar: NSHostingView<CutoutActionBar>

    init(session: EditorSession) {
        self.session = session
        bar = NSHostingView(rootView: CutoutActionBar(cutout: session.cutout, session: session))
        super.init(frame: .zero)
        label.sizingOptions = [.intrinsicContentSize]
        bar.sizingOptions = [.intrinsicContentSize]
        addSubview(label)
        addSubview(bar)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// Only the bar takes clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let local = superview.map({ convert(point, from: $0) }), bar.frame.contains(local) else { return nil }
        return super.hitTest(point)
    }

    /// `canvas` is the zoomed canvas view, whose user space is image points in Cut out mode.
    func update(canvas: NSView) {
        let cutout = session.cutout, model = session.model
        guard model.tool == .cutout, !model.isCropping, let subject = cutout.selectionRect, let text = cutout.label else {
            isHidden = true
            return
        }
        if label.rootView.text != text { label.rootView = CutoutSizeLabel(text: text) }
        let rect = canvas.convert(subject, to: self)
        var visible = bounds
        // The hint bar along the bottom (and its distance from the edge) is not room for it: the bar keeps
        // its 12 pt margin from the hint bar too.
        if cutout.hintBarHeight > 0 {
            visible.size.height = max(0, visible.height - cutout.hintBarHeight - EditorLayoutMetrics.canvasBarBottom)
        }
        let placement = CutoutBarLayout.place(subject: rect, label: label.fittingSize, bar: bar.fittingSize, visible: visible)
        label.frame = placement.label
        bar.frame = placement.bar
        isHidden = false
    }
}

/// A hosting view that never takes clicks (the size label).
private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
