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
// Reference: design/screens/Editor-cutout-light.png, Editor-cutout-dark.png (project/Editor-cutout-light.dc.html).
// Vision's foreground instance masks (macOS 14), independent of FoundationModels.

/// Values from Editor-cutout-light.dc.html, in screen points.
enum CutoutMetrics {
    /// rgba(0,0,0,.45) over the image.
    static let dim = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)
    /// The selected element: 2 pt #FFFFFF outline, 3 pt outside it.
    static let outline: CGFloat = 2
    static let outlineOffset: CGFloat = 3
    static let outlineRadius: CGFloat = 6
    /// "Card, 336 × 152": 12 pt below the element, 11 pt medium #F7F4F2 on #2C2C2E, 4 × 8 pt padding, 6 pt corners.
    static let labelGap: CGFloat = 12
    static let labelFont: CGFloat = 11
    static let labelPadding = CGSize(width: 8, height: 4)
    static let labelRadius: CGFloat = 6
    /// Inspector preview: 150 pt high, 12 pt corners, 8 pt checks of #E6E6E6 on #FFFFFF.
    static let previewHeight: CGFloat = 150
    static let previewRadius: CGFloat = 12
    static let previewInset: CGFloat = 16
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
    var transparent = true { didSet { updatePreview() } }
    var keepPadding = false { didSet { updatePreview() } }
    /// The cut-out of the selection with the toggles applied, for the inspector.
    private(set) var preview: CGImage?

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

    /// Keep edge padding: 16 points in the original's pixels.
    private var padding: Int {
        keepPadding ? Int((Double(CutoutMath.edgePadding) * max(1, model.document.scale)).rounded()) : 0
    }

    func render() -> CGImage? {
        guard let mask = selectionMask else { return nil }
        return CutoutMath.image(original: original, mask: mask, transparent: transparent, padding: padding)
    }

    private func updatePreview() {
        previewTask?.cancel()
        guard let mask = selectionMask else {
            preview = nil
            return
        }
        let frozen = FrozenImage(original), transparent = transparent, padding = padding
        let sendable = SendableMask(mask: mask)
        previewTask = Task {
            let image = await Task.detached(priority: .userInitiated) {
                CutoutMath.image(original: frozen.image, mask: sendable.mask, transparent: transparent, padding: padding).map(FrozenImage.init)
            }.value
            guard !Task.isCancelled else { return }
            preview = image?.image
        }
    }

    /// Copy cut-out: PNG on the clipboard.
    func copy() {
        guard let image = render() else {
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
        guard let image = render() else {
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

    /// Remove background: the selection is lifted to its own layer on background None (one undo step), back to Select.
    func removeBackground() {
        guard let mask = selectionMask, let cutout = CutoutMask(fullMask: mask) else {
            Self.log.notice("Cut out: Remove background without a subject selected")
            CaptureToast.shared.info("Nothing to cut out", detail: "Click a subject first.")
            return
        }
        model.setLift(SubjectLift(mask: cutout, background: .colour(nil)))
        model.tool = .select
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
/// selection outlined with its size below. The context is the canvas view's (flipped, image points, the
/// whole image from 0, 0); `s` is points per screen point.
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
        if let label = cutout.label, let bounds = cutout.selectionBounds {
            drawLabel(label, below: points(bounds, pixelScale), imageSize: imageSize, scale: s)
        }
    }

    private static func points(_ r: PixelRect, _ px: CGFloat) -> CGRect {
        CGRect(x: CGFloat(r.x) / px, y: CGFloat(r.y) / px, width: CGFloat(r.width) / px, height: CGFloat(r.height) / px)
    }

    private static func drawLabel(_ string: String, below r: CGRect, imageSize: CGSize, scale s: CGFloat) {
        let font = NSFont(name: "Geist-Medium", size: CutoutMetrics.labelFont * s) ?? .systemFont(ofSize: CutoutMetrics.labelFont * s, weight: .medium)
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: RedactionMetrics.hiddenInk])
        let size = text.size(), pad = CutoutMetrics.labelPadding
        let chipSize = CGSize(width: size.width + pad.width * 2 * s, height: size.height + pad.height * 2 * s)
        var y = r.maxY + CutoutMetrics.labelGap * s
        // Below the image: above the element instead.
        if y + chipSize.height > imageSize.height { y = max(0, r.minY - CutoutMetrics.labelGap * s - chipSize.height) }
        let x = min(max(0, r.minX), max(0, imageSize.width - chipSize.width))
        let chip = CGRect(origin: CGPoint(x: x, y: y), size: chipSize)
        RedactionMetrics.hiddenFill.setFill()
        NSBezierPath(roundedRect: chip, xRadius: CutoutMetrics.labelRadius * s, yRadius: CutoutMetrics.labelRadius * s).fill()
        text.draw(at: CGPoint(x: chip.minX + pad.width * s, y: chip.midY - size.height / 2))
    }
}

// MARK: - Hint bar

/// The capture overlay's hint bar (Tool-measure.png's style) at the bottom of the canvas while Cut out has
/// objects: "Hover an object  Click select  ⇧ click add  Return remove background  Esc done". On a canvas too
/// narrow for one row (the editor near its minimum width) the same items take two rows. It takes no clicks.
struct CutoutHintBar: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HintBar(items: HintBarMetrics.cutoutItems)
            HintBar(rows: HintBarMetrics.cutoutRows)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Inspector

/// Editor-cutout-light.png: "Cut out" with the Apple Intelligence label, the hint, the preview on a
/// checkerboard, two switches, then Save as capture and Copy cut-out at the bottom.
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
            Text("Click any element in the screenshot. Shift-click to add more.")
                .font(.custom("Geist-Regular", fixedSize: 12))
                .lineSpacing(Theme.lineSpacing(17, size: 12))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            preview
            row("Transparent background", isOn: $cutout.transparent)
            row("Keep edge padding", isOn: $cutout.keepPadding)
            HStack(spacing: 8) {
                Button("Save as capture") { session.saveCutout() }
                    .buttonStyle(EditorSecondaryButtonStyle())
                Button { cutout.copy() } label: { IconLabel(title: "Copy cut-out", icon: "copy") }
                    .buttonStyle(EditorPrimaryButtonStyle())
                    .help("Copy cut-out. Return removes the background in this capture instead.")
            }
            .disabled(cutout.selected.isEmpty)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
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
        .frame(height: CutoutMetrics.previewHeight)
        .clipShape(shape)
        .accessibilityElement()
        .accessibilityLabel(cutout.label.map { "Preview: \($0)" } ?? "Preview")
    }

    private func row(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.custom("Geist-Regular", fixedSize: 13))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .toggleStyle(KappeToggleStyle())
                .labelsHidden()
        }
    }
}

/// #E6E6E6 squares on #FFFFFF in a checkerboard, in both appearances (the design's dark file has the same).
private struct Checkerboard: View {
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
