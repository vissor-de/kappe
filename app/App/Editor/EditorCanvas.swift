// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeEditor
import SwiftUI

// The editor's canvas: an NSScrollView (pinch and ⌘-scroll zoom, space-drag to pan) whose document
// view draws the image and annotations through EditRenderer, the same code the export uses.

/// Canvas area from Editor-light.png: Background colour, 40 pt at the sides, 24 pt above and below,
/// image corners rounded 10 pt on screen.
enum CanvasMetrics {
    static let insets = NSEdgeInsets(top: 24, left: 40, bottom: 24, right: 40)
    static let imageRadius: CGFloat = 10
    static let minZoom: CGFloat = 0.05
    static let maxZoom: CGFloat = 8
    /// Hit tolerance around thin strokes and handles, in screen points.
    static let hitTolerance: CGFloat = 5
}

/// Crop mode from Editor-crop-light.png: 55 % black outside, 1.5 pt white border, rule-of-thirds lines
/// in 40 % white, 10 pt white corner handles with 2 pt corners. All in screen points.
enum CropMetrics {
    static let dim = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55)
    static let border: CGFloat = 1.5
    static let thirds = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.4)
    static let handle: CGFloat = 10
    static let handleRadius: CGFloat = 2
}

struct EditorCanvasRepresentable: NSViewRepresentable {
    let session: EditorSession

    func makeNSView(context: Context) -> EditorScrollView {
        let view = EditorScrollView(session: session)
        session.canvas = view
        return view
    }

    func updateNSView(_ nsView: EditorScrollView, context: Context) {
        nsView.setBannerShown(session.redaction.showsBanner)
        nsView.canvasView.needsDisplay = true
    }
}

/// Keeps a document smaller than the visible area centred.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return rect }
        let doc = documentView.frame
        if rect.width > doc.width { rect.origin.x = (doc.width - rect.width) / 2 }
        if rect.height > doc.height { rect.origin.y = (doc.height - rect.height) / 2 }
        return rect
    }
}

@MainActor
final class EditorScrollView: NSScrollView {
    let session: EditorSession
    let canvasView: EditorCanvasView
    /// Cut out's size label and action bar, over the canvas at screen size.
    private let cutoutOverlay: CutoutSelectionOverlay
    /// Fit follows window resizes until the user zooms.
    private(set) var fitting = true

    init(session: EditorSession) {
        self.session = session
        canvasView = EditorCanvasView(session: session)
        cutoutOverlay = CutoutSelectionOverlay(session: session)
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = canvasView
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        minMagnification = CanvasMetrics.minZoom
        maxMagnification = CanvasMetrics.maxZoom
        drawsBackground = true
        backgroundColor = NSColor(Theme.bg)
        automaticallyAdjustsContentInsets = false
        contentInsets = CanvasMetrics.insets
        NotificationCenter.default.addObserver(self, selector: #selector(didEndMagnify),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        // Above the clip view and the scrollers; it follows scrolling and zooming (both change the clip
        // view's bounds).
        addSubview(cutoutOverlay)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @objc private func clipBoundsChanged() { updateCutoutOverlay() }

    /// Places Cut out's size label and action bar for the current selection, zoom and scroll position.
    func updateCutoutOverlay() {
        if cutoutOverlay.frame != bounds { cutoutOverlay.frame = bounds }
        cutoutOverlay.update(canvas: canvasView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        if fitting, abs(magnification - fitMagnification) > 0.001 { zoomToFit() }
        reportDisplayWidth()
        updateCutoutOverlay()
    }

    /// With the privacy banner above it, the image starts 28 pt below the banner (Editor-light.png)
    /// instead of 24 pt below the top.
    func setBannerShown(_ shown: Bool) {
        var insets = CanvasMetrics.insets
        if shown { insets.top = 28 }
        guard contentInsets.top != insets.top else { return }
        contentInsets = insets
        if fitting { zoomToFit() }
    }

    private func reportDisplayWidth() {
        let width = (canvasView.layoutSize.width * magnification).rounded()
        if session.imageDisplayWidth != width { session.imageDisplayWidth = width }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(canvasView)
    }

    // MARK: Zoom

    /// The canvas changed size (crop mode, crop, padding): fit again unless the user zoomed.
    func canvasSizeChanged() {
        if fitting { zoomToFit() }
    }

    var fitMagnification: CGFloat {
        let size = canvasView.layoutSize
        let available = CGSize(width: bounds.width - contentInsets.left - contentInsets.right,
                               height: bounds.height - contentInsets.top - contentInsets.bottom)
        guard size.width > 0, size.height > 0, available.width > 0, available.height > 0 else { return 1 }
        // Never larger than 100 %: small captures stay sharp.
        return max(CanvasMetrics.minZoom, min(1, available.width / size.width, available.height / size.height))
    }

    func zoomToFit() {
        fitting = true
        setZoom(fitMagnification, centeredAt: nil)
    }

    func zoom(to value: CGFloat) {
        fitting = false
        setZoom(value, centeredAt: nil)
    }

    /// Steps of ⌘+ and ⌘-: 25 % up to 800 %.
    static let steps: [CGFloat] = [0.05, 0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8]

    func zoomIn() { zoom(to: Self.steps.first { $0 > magnification + 0.001 } ?? CanvasMetrics.maxZoom) }
    func zoomOut() { zoom(to: Self.steps.last { $0 < magnification - 0.001 } ?? CanvasMetrics.minZoom) }

    private func setZoom(_ value: CGFloat, centeredAt point: NSPoint?) {
        let clamped = min(CanvasMetrics.maxZoom, max(CanvasMetrics.minZoom, value))
        let centre = point ?? NSPoint(x: canvasView.bounds.midX, y: canvasView.bounds.midY)
        setMagnification(clamped, centeredAt: centre)
        session.zoom = clamped
        canvasView.needsDisplay = true
        reportDisplayWidth()
    }

    @objc private func didEndMagnify() {
        fitting = false
        session.zoom = magnification
        canvasView.needsDisplay = true
        reportDisplayWidth()
    }

    /// ⌘ or ⌥ with the scroll wheel zooms around the pointer; plain scrolling pans.
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            fitting = false
            let factor = pow(1.01, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8))
            let point = canvasView.convert(event.locationInWindow, from: nil)
            setZoom(magnification * factor, centeredAt: point)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        fitting = false
        super.magnify(with: event)
        session.zoom = magnification
    }
}

/// Draws and edits. Coordinates are image points, origin top left.
@MainActor
final class EditorCanvasView: NSView, NSTextViewDelegate {
    let session: EditorSession
    private var model: EditorModel { session.model }

    private enum Drag {
        case create(UUID)
        case move(last: CGPoint)
        case handle(UUID, Handle)
        case pan(last: NSPoint)
        case cropCorner(CropMath.Corner)
        case cropMove(last: CGPoint)
        case cropSpan(anchor: CGPoint)
        /// The lifted subject, from where the mouse went down and the lift as it was then.
        case liftMove(down: CGPoint, start: SubjectLift)
        case liftResize(SubjectHandle, down: CGPoint, start: SubjectLift)
        /// A drag on the subject while its background keeps it in place (Original, Blur).
        case liftBlocked
    }
    private var drag: Drag?
    private var spaceDown = false
    /// The pointer shows a hand or resize cursor for the lifted subject.
    private var showsLiftCursor = false
    private var textField: LabelTextView?

    init(session: EditorSession) {
        self.session = session
        let size = EditRenderer.layout(session.model.document).canvas
        super.init(frame: NSRect(origin: .zero, size: size))
        observe()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Redraws whenever the document, selection or text editing changes.
    private func observe() {
        withObservationTracking {
            _ = model.document
            _ = model.selection
            _ = model.subjectSelected
            _ = model.editingText
            _ = model.cropDraft
            _ = session.zoom
            _ = session.wallpaper
            _ = session.redaction.showsReview
            _ = session.redaction.pending
            _ = session.redaction.unchecked
            _ = model.tool
            _ = session.cutout.detection
            _ = session.cutout.hovered
            _ = session.cutout.selected
            _ = session.cutout.hintBarHeight
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.needsDisplay = true
                self.syncSize()
                self.syncTextField()
                (self.enclosingScrollView as? EditorScrollView)?.updateCutoutOverlay()
                self.observe()
            }
        }
    }

    private var zoom: CGFloat { (enclosingScrollView?.magnification ?? 1) }

    /// Crop and cut out modes show the whole image; otherwise the crop with its padding and background.
    var layout: EditRenderer.Layout { EditRenderer.layout(model.document, cropping: model.isCropping || isCuttingOut) }
    private var isCuttingOut: Bool { model.tool == .cutout }
    var layoutSize: CGSize { layout.canvas }

    private func syncSize() {
        let size = layoutSize
        guard frame.size != size else { return }
        setFrameSize(size)
        (enclosingScrollView as? EditorScrollView)?.canvasSizeChanged()
    }

    /// Image pixels per image point.
    private var pixelScale: CGFloat {
        let doc = model.document
        return doc.imageWidth > 0 ? doc.pixelSize.width / doc.imageWidth : 1
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        defer { BenchmarkProbe.fire(.editorDrew) }
        #endif
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if model.document.presentation.background == .wallpaper, session.wallpaper == nil {
            Task { await session.loadWallpaperIfNeeded() }
        }
        let radius = CanvasMetrics.imageRadius / zoom
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        if isCuttingOut {
            // The original alone (cut out works on it), dimmed, with the subjects on top.
            let size = model.document.imageSize
            ctx.saveGState()
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(session.original, in: CGRect(origin: .zero, size: size))
            ctx.restoreGState()
            CutoutCanvas.draw(session.cutout, original: session.original, imageSize: size, pixelScale: pixelScale,
                              scale: 1 / zoom, in: ctx)
            ctx.restoreGState()
            return
        }
        let cropping = model.isCropping
        EditRenderer.draw(model.document, image: session.original, in: ctx,
                          overlay: .init(selected: model.selection, handleScale: 1 / zoom, hiddenText: model.editingText),
                          cropping: cropping, wallpaper: session.wallpaper)
        if cropping, let draft = model.cropDraft { drawCrop(draft, in: ctx) }
        if !cropping, model.subjectSelected, let lift = model.document.lift, !lift.subjectHidden {
            let placed = lift.placedBounds(scale: model.document.scale)
                .offsetBy(dx: layout.imageOrigin.x, dy: layout.imageOrigin.y)
            CutoutCanvas.drawSubjectSelection(placed, scale: 1 / zoom, in: ctx)
        }
        if !cropping {
            let origin = layout.imageOrigin
            RedactionCanvas.drawHiddenLabels(model.document, selection: model.selection, origin: origin, scale: 1 / zoom, in: ctx)
            RedactionCanvas.drawSuggestions(session.redaction, origin: origin, scale: 1 / zoom, in: ctx)
        }
        ctx.restoreGState()
    }

    /// The crop in points, in crop mode (where the canvas is the whole image).
    private func cropRect(_ draft: PixelRect) -> CGRect {
        let s = pixelScale
        return CGRect(x: CGFloat(draft.x) / s, y: CGFloat(draft.y) / s, width: CGFloat(draft.width) / s, height: CGFloat(draft.height) / s)
    }

    private func drawCrop(_ draft: PixelRect, in ctx: CGContext) {
        let r = cropRect(draft)
        let px = 1 / zoom
        ctx.setFillColor(CropMetrics.dim)
        ctx.addRect(bounds)
        ctx.addRect(r)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(CropMetrics.border * px)
        ctx.stroke(r.insetBy(dx: CropMetrics.border * px / 2, dy: CropMetrics.border * px / 2))
        ctx.setFillColor(CropMetrics.thirds)
        for i in 1...2 {
            let f = CGFloat(i) / 3
            ctx.fill(CGRect(x: r.minX + r.width * f, y: r.minY, width: px, height: r.height))
            ctx.fill(CGRect(x: r.minX, y: r.minY + r.height * f, width: r.width, height: px))
        }
        let size = CropMetrics.handle * px, radius = CropMetrics.handleRadius * px
        ctx.setFillColor(.white)
        for corner in cropCorners(r).values {
            ctx.addPath(CGPath(roundedRect: CGRect(x: corner.x - size / 2, y: corner.y - size / 2, width: size, height: size),
                               cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        ctx.fillPath()
    }

    private func cropCorners(_ r: CGRect) -> [CropMath.Corner: CGPoint] {
        [.topLeft: CGPoint(x: r.minX, y: r.minY), .topRight: CGPoint(x: r.maxX, y: r.minY),
         .bottomLeft: CGPoint(x: r.minX, y: r.maxY), .bottomRight: CGPoint(x: r.maxX, y: r.maxY)]
    }

    // MARK: Mouse

    /// The event's location in image points (the canvas may have padding and a crop before the image).
    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let origin = layout.imageOrigin
        return CGPoint(x: p.x - origin.x, y: p.y - origin.y)
    }

    private func pixel(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * pixelScale, y: p.y * pixelScale) }

    private func cropMouseDown(_ p: CGPoint) {
        guard let draft = model.cropDraft else { return }
        let r = cropRect(draft)
        let reach = (CropMetrics.handle / 2 + CanvasMetrics.hitTolerance) / zoom
        if let corner = cropCorners(r).first(where: { hypot($0.value.x - p.x, $0.value.y - p.y) <= reach })?.key {
            drag = .cropCorner(corner)
        } else if r.contains(p) {
            drag = .cropMove(last: pixel(p))
        } else {
            let anchor = pixel(p)
            model.spanCrop(from: anchor, to: anchor)
            drag = .cropSpan(anchor: anchor)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if spaceDown {
            drag = .pan(last: event.locationInWindow)
            NSCursor.closedHand.set()
            return
        }
        let p = point(event)
        if model.isCropping {
            cropMouseDown(p)
            return
        }
        if isCuttingOut {
            session.cutout.click(at: p, adding: event.modifierFlags.contains(.shift))
            return
        }
        let tolerance = CanvasMetrics.hitTolerance / zoom
        if model.editingText != nil { model.finishText() }

        // While reviewing, a click on a suggestion ticks or unticks it.
        if session.redaction.showsReview, let item = session.redaction.item(at: p) {
            session.redaction.toggle(item.id)
            return
        }

        // Handles of the selection work with every tool.
        if let (id, handle) = model.handle(at: p, tolerance: CanvasMetrics.hitTolerance * 1.5 / zoom) {
            model.beginGesture()
            drag = .handle(id, handle)
            return
        }
        let hit = model.hitTest(p, tolerance: tolerance)
        // Double-click on a label edits it, with any tool.
        if event.clickCount == 2, let hit, model.document[hit]?.kind == .text {
            model.beginEditingText(hit)
            return
        }
        // The text tool on an existing label edits it rather than adding another.
        if model.tool == .text, let hit, model.document[hit]?.kind == .text {
            model.beginEditingText(hit)
            return
        }
        if model.tool == .select {
            // With a lifted subject: its handles when it is selected, then what is in front of it, its pixels,
            // then what is behind it.
            if let lift = model.document.lift {
                if let handle = liftHandle(at: p, lift: lift) {
                    beginLiftDrag(lift, .liftResize(handle, down: p, start: lift))
                    return
                }
                if case .subject? = model.hitLayer(p, tolerance: tolerance) {
                    model.selectSubject()
                    beginLiftDrag(lift, .liftMove(down: p, start: lift))
                    return
                }
            }
            if let hit {
                if event.modifierFlags.contains(.shift) {
                    if model.selection.contains(hit) { model.selection.remove(hit) } else { model.selection.insert(hit) }
                } else if !model.selection.contains(hit) {
                    model.selection = [hit]
                }
                model.beginGesture()
                drag = .move(last: p)
            } else {
                model.deselectAll()
            }
            return
        }
        guard model.tool.isAvailable, model.tool.kind != nil, let id = model.create(at: p) else { return }
        drag = .create(id)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        let constrain = event.modifierFlags.contains(.shift)
        switch drag {
        case let .create(id):
            model.drag(id, to: p, constrain: constrain)
        case let .move(last):
            model.moveSelection(by: CGVector(dx: p.x - last.x, dy: p.y - last.y))
            drag = .move(last: p)
        case let .handle(id, handle):
            model.move(handle, of: id, to: p, constrain: constrain)
        case let .pan(last):
            let now = event.locationInWindow
            guard let clip = enclosingScrollView?.contentView else { return }
            var origin = clip.bounds.origin
            origin.x -= (now.x - last.x) / zoom
            origin.y += (now.y - last.y) / zoom
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            enclosingScrollView?.reflectScrolledClipView(clip)
            drag = .pan(last: now)
        case let .cropCorner(corner):
            model.moveCropCorner(corner, to: pixel(p))
        case let .cropMove(last):
            let now = pixel(p)
            let dx = Int((now.x - last.x).rounded()), dy = Int((now.y - last.y).rounded())
            guard dx != 0 || dy != 0 else { return }
            model.moveCrop(dx: dx, dy: dy)
            drag = .cropMove(last: CGPoint(x: last.x + CGFloat(dx), y: last.y + CGFloat(dy)))
        case let .cropSpan(anchor):
            model.spanCrop(from: anchor, to: pixel(p))
        case let .liftMove(down, start):
            var next = start
            next.offset = CGPoint(x: start.offset.x + p.x - down.x, y: start.offset.y + p.y - down.y)
            model.setLiftPlacement(next)
        case let .liftResize(handle, down, start):
            model.setLiftPlacement(start.resized(handle, by: CGVector(dx: p.x - down.x, dy: p.y - down.y),
                                                 scale: model.document.scale))
        case .liftBlocked:
            session.explainLiftStaysInPlace()
        case nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case let .create(id):
            model.finishCreate(id)
            // Steps keep the step tool for the next number; other tools too, the new object stays selected.
        case .move, .handle:
            model.endGesture()
        case .liftMove, .liftResize:
            model.endGesture()
            drag = nil
            updateLiftCursor(at: point(event))
        case .pan:
            (spaceDown ? NSCursor.openHand : NSCursor.arrow).set()
        case .cropCorner, .cropMove, .cropSpan, .liftBlocked, nil:
            break
        }
        drag = nil
    }

    // MARK: Lifted subject

    /// A handle of the selected subject under `p` (image points). Hidden subjects have none.
    private func liftHandle(at p: CGPoint, lift: SubjectLift) -> SubjectHandle? {
        guard model.subjectSelected, !lift.subjectHidden else { return nil }
        return lift.handle(at: p, scale: model.document.scale, outset: CutoutMetrics.selectionOffset / zoom,
                           tolerance: CanvasMetrics.hitTolerance * 1.5 / zoom)
    }

    /// Moving and resizing need a Colour background (or None): Original and Blur keep the subject where it
    /// was, since nothing could fill the hole it would leave.
    private func beginLiftDrag(_ lift: SubjectLift, _ next: Drag) {
        guard lift.background.allowsMoving else {
            drag = .liftBlocked
            return
        }
        model.beginGesture()
        drag = next
        if case .liftMove = next { NSCursor.closedHand.set() }
    }

    /// Open hand over a movable subject, resize cursors on its handles, the arrow elsewhere.
    private func updateLiftCursor(at p: CGPoint) {
        guard model.tool == .select, !spaceDown, drag == nil, let lift = model.document.lift,
              lift.background.allowsMoving else {
            if showsLiftCursor { NSCursor.arrow.set(); showsLiftCursor = false }
            return
        }
        if let handle = liftHandle(at: p, lift: lift) {
            Self.resizeCursor(handle).set()
            showsLiftCursor = true
        } else if case .subject? = model.hitLayer(p, tolerance: CanvasMetrics.hitTolerance / zoom) {
            NSCursor.openHand.set()
            showsLiftCursor = true
        } else if showsLiftCursor {
            NSCursor.arrow.set()
            showsLiftCursor = false
        }
    }

    static func resizeCursor(_ handle: SubjectHandle) -> NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch handle {
            case .topLeft: .topLeft
            case .top: .top
            case .topRight: .topRight
            case .right: .right
            case .bottomRight: .bottomRight
            case .bottom: .bottom
            case .bottomLeft: .bottomLeft
            case .left: .left
            }
            return NSCursor.frameResize(position: position, directions: .all)
        }
        // macOS 14 has no public diagonal resize cursor.
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 49, flags.isEmpty {   // space: pan while held
            if !spaceDown { spaceDown = true; NSCursor.openHand.set() }
            return
        }
        if model.isCropping {
            switch event.keyCode {
            case 36, 76:   // Return: apply
                model.applyCrop()
                return
            case 53:   // Escape: cancel
                model.cancelCrop()
                return
            case 123, 124, 125, 126:   // arrows move the crop 1 pixel, Shift 10
                let step = flags.contains(.shift) ? 10 : 1
                switch event.keyCode {
                case 123: model.moveCrop(dx: -step, dy: 0)
                case 124: model.moveCrop(dx: step, dy: 0)
                case 125: model.moveCrop(dx: 0, dy: step)
                default: model.moveCrop(dx: 0, dy: -step)
                }
                return
            default:
                break
            }
        }
        // Cut out: Return lifts the selection to its own layer, Escape leaves the mode.
        if isCuttingOut, flags.isEmpty {
            switch event.keyCode {
            case 36, 76:
                if !session.cutout.selected.isEmpty { session.cutout.liftToLayer() }
                return
            case 53:
                model.tool = .select
                return
            default:
                break
            }
        }
        // Return in the review: Hide N items.
        if session.redaction.showsReview, event.keyCode == 36 || event.keyCode == 76, flags.isEmpty,
           !session.redaction.checked.isEmpty {
            session.redaction.hideChecked()
            return
        }
        switch event.keyCode {
        case 51, 117:   // Delete, forward Delete; the selected subject goes back into the screenshot
            if model.subjectSelected { model.removeLift() } else { model.deleteSelection() }
            return
        case 53:   // Escape
            if model.editingText != nil {
                model.finishText()
            } else if session.redaction.showsReview {
                session.redaction.endReview()
            } else {
                model.deselectAll()
            }
            return
        case 123, 124, 125, 126:   // arrows nudge 1 pt, Shift 10 pt
            guard !model.selection.isEmpty || model.subjectSelected else { break }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            let v: CGVector = switch event.keyCode {
            case 123: CGVector(dx: -step, dy: 0)
            case 124: CGVector(dx: step, dy: 0)
            case 125: CGVector(dx: 0, dy: step)
            default: CGVector(dx: 0, dy: -step)
            }
            if model.subjectSelected {
                // A run of presses less than a second apart is one undo step.
                if model.document.lift?.background.allowsMoving == true { model.nudgeLift(by: v) } else { session.explainLiftStaysInPlace() }
                return
            }
            model.change { doc in
                for i in doc.annotations.indices where model.selection.contains(doc.annotations[i].id) { doc.annotations[i].offset(by: v) }
            }
            return
        default:
            break
        }
        if flags.isEmpty, let char = event.charactersIgnoringModifiers?.lowercased().first,
           let tool = EditorTool.allCases.first(where: { $0.key == char }) {
            session.select(tool)
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            spaceDown = false
            if drag == nil { NSCursor.arrow.set() }
            return
        }
        super.keyUp(with: event)
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = point(event)
        if isCuttingOut { return cutoutMenu(at: p) }
        if let hit = model.hitTest(p, tolerance: CanvasMetrics.hitTolerance / zoom), !model.selection.contains(hit) {
            model.selection = [hit]
        }
        let menu = NSMenu()
        if !model.selection.isEmpty {
            menu.addItem(ClosureMenuItem("Duplicate") { [model] in model.duplicateSelection() })
            menu.addItem(ClosureMenuItem("Bring to Front") { [model] in model.arrange(.front) })
            menu.addItem(ClosureMenuItem("Bring Forward") { [model] in model.arrange(.forward) })
            menu.addItem(ClosureMenuItem("Send Backward") { [model] in model.arrange(.backward) })
            menu.addItem(ClosureMenuItem("Send to Back") { [model] in model.arrange(.back) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Delete") { [model] in model.deleteSelection() })
            menu.addItem(.separator())
        }
        let session = session
        menu.addItem(ClosureMenuItem("Copy Image", key: "c", modifiers: .command) { session.copyImage() })
        menu.addItem(ClosureMenuItem("Copy for AI", key: "c", modifiers: [.command, .shift]) { session.copyForAI() })
        menu.addItem(ClosureMenuItem("Save As…") { session.saveAs() })
        menu.addItem(ClosureMenuItem("Keep as Text") { [weak self] in
            NoteService.shared.keepAsText(session.capture.id, screen: self?.window?.screen)
        })
        menu.addItem(ClosureMenuItem("Share…") { [weak self] in
            guard let self else { return }
            session.share(from: self, at: NSRect(origin: self.convert(event.locationInWindow, from: nil), size: .zero))
        })
        menu.addItem(.separator())
        if model.document.lift != nil {
            menu.addItem(ClosureMenuItem("Restore Background") { [model] in model.removeLift() })
        }
        let revert = ClosureMenuItem("Revert to Original") { session.revertToOriginal() }
        revert.isEnabled = session.canRevert
        menu.autoenablesItems = false
        menu.addItem(revert)
        return menu
    }

    /// Cut out's actions on the selection (right-clicking a subject selects it first), and Remove background,
    /// which the design's inspector has no button for.
    private func cutoutMenu(at p: CGPoint) -> NSMenu {
        let cutout = session.cutout, session = session
        if cutout.hovered != nil, !cutout.selected.contains(where: { $0 == cutout.hovered }) {
            cutout.click(at: p, adding: false)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let has = !cutout.selected.isEmpty
        let items = [
            ClosureMenuItem("Lift to Layer") { cutout.liftToLayer() },
            ClosureMenuItem("Copy Cut-out") { cutout.copy() },
            ClosureMenuItem("Save as Capture") { session.saveCutout() },
            ClosureMenuItem("Remove Background") { cutout.removeBackground() },
        ]
        for item in items {
            item.isEnabled = has
            menu.addItem(item)
        }
        if model.document.lift != nil {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Restore Background") { [model] in model.removeLift() })
        }
        return menu
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        if isCuttingOut { session.cutout.hover(at: point(event)) } else { updateLiftCursor(at: point(event)) }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if isCuttingOut { session.cutout.hover(at: nil) }
        super.mouseExited(with: event)
    }

    // MARK: Text editing

    /// Puts a text view over the label being typed into, in the label's font, so the canvas zoom applies.
    private func syncTextField() {
        guard let id = model.editingText, let annotation = model.document[id] else {
            textField?.removeFromSuperview()
            textField = nil
            return
        }
        let field = textField ?? makeTextField()
        if field.annotationID != id {
            field.annotationID = id
            field.string = annotation.text ?? ""
        }
        let font = NSFont(name: "Geist-SemiBold", size: annotation.textPoints) ?? .systemFont(ofSize: annotation.textPoints, weight: .semibold)
        field.font = font
        field.textColor = NSColor(cgColor: annotation.color.labelInk)
        field.insertionPointColor = NSColor(cgColor: annotation.color.labelInk) ?? .white
        let bounds = annotation.bounds.offsetBy(dx: layout.imageOrigin.x, dy: layout.imageOrigin.y)
        let pad = annotation.labelPadding
        field.frame = NSRect(x: bounds.minX + pad.width, y: bounds.minY + pad.height,
                             width: max(bounds.width - pad.width * 2, 4) + 40, height: bounds.height - pad.height * 2)
        if window?.firstResponder !== field { window?.makeFirstResponder(field) }
    }

    private func makeTextField() -> LabelTextView {
        let field = LabelTextView(frame: .zero)
        field.delegate = self
        field.drawsBackground = false
        field.isRichText = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = false
        field.textContainer?.size = NSSize(width: 100_000, height: 100_000)
        field.isHorizontallyResizable = true
        field.allowsUndo = false
        field.onCommit = { [weak self] in
            guard let self else { return }
            self.model.finishText()
            self.window?.makeFirstResponder(self)
        }
        addSubview(field)
        textField = field
        return field
    }

    func textDidChange(_ notification: Notification) {
        guard let field = textField, let id = field.annotationID else { return }
        model.setText(id, field.string)
    }
}

/// The text view for a label: Return finishes, Shift-Return adds a line, Escape finishes.
final class LabelTextView: NSTextView {
    var annotationID: UUID?
    var onCommit: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCommit(); return }
        if event.keyCode == 36 || event.keyCode == 76 {
            if event.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil) } else { onCommit() }
            return
        }
        super.keyDown(with: event)
    }
}
