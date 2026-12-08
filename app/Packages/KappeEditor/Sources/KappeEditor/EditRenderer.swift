// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreText
import Foundation

/// Draws the image and its annotations with Core Graphics. The editor canvas and the export both
/// use `draw`, so the canvas shows exactly what is saved.
public enum EditRenderer {
    /// Options for the canvas only; the export uses none of them.
    public struct Overlay: Sendable {
        public var selected: Set<UUID> = []
        /// Points per screen point (1 ÷ zoom), so handles keep their size at any zoom.
        public var handleScale: CGFloat = 1
        /// A text object being typed into: its text is drawn by the field, only its label here.
        public var hiddenText: UUID?
        public init(selected: Set<UUID> = [], handleScale: CGFloat = 1, hiddenText: UUID? = nil) {
            self.selected = selected
            self.handleScale = handleScale
            self.hiddenText = hiddenText
        }
    }

    /// Where things go on the canvas, in points: the output size, where image point (0, 0) lands,
    /// and the visible part of the image (in image points).
    public struct Layout: Equatable, Sendable {
        public var canvas: CGSize
        public var imageOrigin: CGPoint
        public var content: CGRect
    }

    /// Crop and padding applied. `cropping` (crop mode) shows the whole image with nothing around it.
    public static func layout(_ document: EditDocument, cropping: Bool = false) -> Layout {
        let full = CGRect(origin: .zero, size: document.imageSize)
        if cropping { return Layout(canvas: full.size, imageOrigin: .zero, content: full) }
        let content = document.contentRect
        let scale = document.scale > 0 ? document.scale : 1
        // Whole pixels of padding, so the output size is exact.
        let pad = (Double(max(0, document.presentation.padding)) * scale).rounded() / scale
        return Layout(canvas: CGSize(width: content.width + 2 * pad, height: content.height + 2 * pad),
                      imageOrigin: CGPoint(x: pad - content.minX, y: pad - content.minY), content: content)
    }

    /// The output size in pixels: the crop plus padding at the document's scale.
    public static func outputPixelSize(_ document: EditDocument) -> CGSize {
        let canvas = layout(document).canvas
        let scale = document.scale > 0 ? document.scale : 1
        return CGSize(width: (canvas.width * scale).rounded(), height: (canvas.height * scale).rounded())
    }

    /// Draws into `context`, whose user space is canvas points with the origin top left (y down):
    /// background, then the image (cropped), its blur and pixelate areas, then the other objects.
    /// With a lifted subject: background, the lift's background, the objects behind the subject, the subject,
    /// the other objects (see `drawLifted`).
    /// `wallpaper` is the desktop picture for the Wallpaper background; without one it falls back to Dark.
    public static func draw(_ document: EditDocument, image: CGImage?, in context: CGContext, overlay: Overlay? = nil,
                            cropping: Bool = false, wallpaper: CGImage? = nil) {
        let layout = layout(document, cropping: cropping)
        if !cropping { drawBackground(document.presentation.background, size: layout.canvas, wallpaper: wallpaper, in: context) }
        context.saveGState()
        context.translateBy(x: layout.imageOrigin.x, y: layout.imageOrigin.y)
        context.saveGState()
        // Objects outside the crop stay in the document but are not drawn.
        context.clip(to: layout.content)
        if let lift = document.lift {
            drawLifted(lift, document: document, image: image, in: context, hiddenText: overlay?.hiddenText)
        } else {
            if let image { drawPixels(document, image: image, in: context) }
            drawSolids(document, in: context)
            for annotation in document.annotations where !annotation.kind.isEffect && !annotation.hidden {
                draw(annotation, in: context, hideText: overlay?.hiddenText == annotation.id)
            }
        }
        context.restoreGState()
        if let overlay {
            for annotation in document.annotations where overlay.selected.contains(annotation.id) && !annotation.hidden {
                drawSelection(annotation, in: context, scale: overlay.handleScale)
            }
        }
        context.restoreGState()
    }

    /// The finished image: the crop at the original's pixel density, plus padding and background.
    public static func render(_ document: EditDocument, original: CGImage, wallpaper: CGImage? = nil) -> CGImage? {
        let canvas = layout(document).canvas
        let sx = CGFloat(original.width) / CGFloat(document.imageWidth), sy = CGFloat(original.height) / CGFloat(document.imageHeight)
        let width = Int((canvas.width * sx).rounded()), height = Int((canvas.height * sy).rounded())
        guard width > 0, height > 0 else { return nil }
        let space = original.colorSpace?.model == .rgb ? original.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Points to pixels, top-left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: sx, y: -sy)
        draw(document, image: original, in: context, wallpaper: wallpaper)
        return context.makeImage()
    }

    /// The original and its blur and pixelate areas, in image points.
    static func drawPixels(_ document: EditDocument, image: CGImage, in context: CGContext) {
        let size = document.imageSize
        drawImage(image, in: CGRect(origin: .zero, size: size), context: context)
        let pixelsPerPoint = CGFloat(image.width) / max(1, size.width)
        for annotation in document.annotations where annotation.kind.isEffect && annotation.kind != .solid {
            drawEffect(annotation, image: image, pixelsPerPoint: pixelsPerPoint, imageSize: size, in: context)
        }
    }

    /// Solid boxes cover the effects too: they are the strongest way to hide.
    static func drawSolids(_ document: EditDocument, in context: CGContext) {
        let size = document.imageSize
        for annotation in document.annotations where annotation.kind == .solid {
            let rect = annotation.rect.intersection(CGRect(origin: .zero, size: size))
            guard !rect.isNull else { continue }
            context.setFillColor(annotation.color.cgColor())
            context.fill(rect)
        }
    }

    /// Lift to layer, in image points: the lift's background over the image's area, the objects behind the
    /// subject, the subject, then the other objects. Blur, pixelate and solid boxes belong to the pixels, not
    /// to the object order: they show wherever the screenshot shows, in the background and in the subject
    /// alike (a solid box is never uncovered by the subject drawn over it).
    static func drawLifted(_ lift: SubjectLift, document: EditDocument, image: CGImage?, in context: CGContext,
                           hiddenText: UUID?) {
        let area = CGRect(origin: .zero, size: document.imageSize)
        switch lift.backgroundHidden ? nil : lift.background {
        case nil:
            break   // hidden in the Layers panel: nothing where the screenshot was
        case .original?:
            if let image { drawPixels(document, image: image, in: context) }
            drawSolids(document, in: context)
        case .blur?:
            if let image {
                if let blurred = LiftBlur.image(document, image: image, points: lift.background.blurPoints) {
                    drawImage(blurred, in: area, context: context)
                } else {
                    drawPixels(document, image: image, in: context)
                }
            }
            drawSolids(document, in: context)
        case .colour(let colour)?:
            if let colour {
                context.setFillColor(color(colour.hex))
                context.fill(area)
            }
        }
        let behind = document.behindCount
        for annotation in document.annotations[..<behind] where !annotation.kind.isEffect && !annotation.hidden {
            draw(annotation, in: context, hideText: hiddenText == annotation.id)
        }
        if let image, !lift.subjectHidden {
            context.saveGState()
            context.concatenate(lift.placement(scale: document.scale))
            clip(to: lift.mask, document: document, in: context)
            drawPixels(document, image: image, in: context)
            drawSolids(document, in: context)
            context.restoreGState()
        }
        for annotation in document.annotations[behind...] where !annotation.kind.isEffect && !annotation.hidden {
            draw(annotation, in: context, hideText: hiddenText == annotation.id)
        }
    }

    /// The lifted subject alone, at the original's pixel density and its own size (not moved or scaled), on
    /// transparency, cropped to its mask's bounds: Copy subject only, Save subject as capture and the Layers
    /// thumbnail. Its pixels are the screenshot's with the blur, pixelate and solid areas, as drawn.
    public static func subjectImage(_ document: EditDocument, original: CGImage) -> CGImage? {
        guard let lift = document.lift else { return nil }
        let b = lift.mask.bounds
        guard b.width > 0, b.height > 0 else { return nil }
        let space = original.colorSpace?.model == .rgb ? original.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: b.width, height: b.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sx = CGFloat(original.width) / CGFloat(max(1, document.imageWidth))
        let sy = CGFloat(original.height) / CGFloat(max(1, document.imageHeight))
        // Image points to the output's pixels, top-left origin, the mask's bounds at (0, 0).
        context.translateBy(x: -CGFloat(b.x), y: CGFloat(b.height + b.y))
        context.scaleBy(x: sx, y: -sy)
        clip(to: lift.mask, document: document, in: context)
        drawPixels(document, image: original, in: context)
        drawSolids(document, in: context)
        return context.makeImage()
    }

    /// Clips the flipped (top-left, image points) user space to a cutout mask; outside its bounds nothing shows.
    static func clip(to cutout: CutoutMask, document: EditDocument, in context: CGContext) {
        let s = document.scale > 0 ? CGFloat(document.scale) : 1
        let b = cutout.bounds
        let rect = CGRect(x: CGFloat(b.x) / s, y: CGFloat(b.y) / s, width: CGFloat(b.width) / s, height: CGFloat(b.height) / s)
        guard let mask = cutout.alphaMask?.cgImage else {
            context.clip(to: rect)
            return
        }
        // Masks are drawn y-up: flip around the rect, clip, flip back (the clip stays).
        let flip = CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: 1, y: -1)
        context.concatenate(flip)
        context.clip(to: CGRect(origin: .zero, size: rect.size), mask: mask)
        context.concatenate(flip.inverted())
    }

    /// Draws a CGImage into a rect of the flipped (top-left) user space.
    static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    // MARK: Background

    static func drawBackground(_ background: PresentationBackground, size: CGSize, wallpaper: CGImage?, in ctx: CGContext) {
        let rect = CGRect(origin: .zero, size: size)
        switch background {
        case .none:
            return   // transparent padding
        case .light:
            ctx.setFillColor(color(PresentationBackground.lightColor))
            ctx.fill(rect)
        case .dark:
            ctx.setFillColor(color(PresentationBackground.darkColor))
            ctx.fill(rect)
        case .wallpaper:
            guard let wallpaper, wallpaper.width > 0, wallpaper.height > 0 else {
                ctx.setFillColor(color(PresentationBackground.darkColor))
                ctx.fill(rect)
                return
            }
            // Fills the canvas keeping its aspect ratio, centred, the overflow cut off.
            let factor = max(size.width / CGFloat(wallpaper.width), size.height / CGFloat(wallpaper.height))
            let w = CGFloat(wallpaper.width) * factor, h = CGFloat(wallpaper.height) * factor
            ctx.saveGState()
            ctx.clip(to: rect)
            drawImage(wallpaper, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h), context: ctx)
            ctx.restoreGState()
        }
    }

    static func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    // MARK: Effects

    /// Blur or pixelate the original's pixels under the object's rectangle.
    static func drawEffect(_ a: Annotation, image: CGImage, pixelsPerPoint s: CGFloat, imageSize: CGSize, in ctx: CGContext) {
        let rect = a.rect.intersection(CGRect(origin: .zero, size: imageSize))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return }
        let pixels = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 1, pixels.height >= 1,
              let effect = EffectRenderer.image(kind: a.kind, strength: a.strength ?? .medium, of: image, pixels: pixels,
                                                pixelsPerPoint: s) else { return }
        drawImage(effect, in: CGRect(x: pixels.minX / s, y: pixels.minY / s, width: pixels.width / s, height: pixels.height / s),
                  context: ctx)
    }

    // MARK: Objects

    static func draw(_ a: Annotation, in ctx: CGContext, hideText: Bool = false) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color = a.color.cgColor()
        let w = a.width.points(for: a.kind)
        switch a.kind {
        case .line:
            ctx.setStrokeColor(color)
            ctx.setLineWidth(w)
            ctx.setLineCap(.round)
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()
        case .arrow:
            drawArrow(a, width: w, color: color, in: ctx)
        case .rectangle:
            let r = a.rect.insetBy(dx: w / 2, dy: w / 2)
            guard r.width > 0, r.height > 0 else { return }
            let radius = min(max(0, EditorMetrics.rectangleRadius - w / 2), r.width / 2, r.height / 2)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(w)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()
        case .ellipse:
            let r = a.rect.insetBy(dx: w / 2, dy: w / 2)
            guard r.width > 0, r.height > 0 else { return }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(w)
            ctx.strokeEllipse(in: r)
        case .blur, .pixelate, .solid:
            return   // drawn with the image, see drawEffect and the solid boxes in draw(_:image:in:)
        case .highlighter:
            ctx.setFillColor(a.color.cgColor(alpha: EditorMetrics.highlighterAlpha))
            ctx.fill(a.rect)
        case .step:
            ctx.setFillColor(color)
            ctx.fillEllipse(in: a.bounds)
            drawLines(a, in: a.bounds, color: a.color.labelInk, in: ctx)
        case .text:
            let bounds = a.bounds
            let radius = EditorMetrics.labelRadius * a.textPoints / EditorMetrics.stepFontSize
            ctx.setFillColor(color)
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
            if !hideText { drawLines(a, in: bounds, color: a.color.labelInk, in: ctx) }
        }
    }

    /// Shaft with a round cap, ending at the base of a filled, round-cornered triangular head
    /// (Editor-light.png: 4 pt stroke, head about 4× the stroke long).
    static func drawArrow(_ a: Annotation, width w: CGFloat, color: CGColor, in ctx: CGContext) {
        let tip = a.end
        let from = a.arrowStyle == .curved ? a.curveControl : a.start
        let dx = tip.x - from.x, dy = tip.y - from.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let ux = dx / length, uy = dy / length
        let headLength = max(8, w * 4.2), halfWidth = max(6, w * 3.6)
        let base = CGPoint(x: tip.x - ux * headLength, y: tip.y - uy * headLength)
        let left = CGPoint(x: base.x - uy * halfWidth, y: base.y + ux * halfWidth)
        let right = CGPoint(x: base.x + uy * halfWidth, y: base.y - ux * halfWidth)

        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: a.start)
        if a.arrowStyle == .curved {
            ctx.addQuadCurve(to: base, control: a.curveControl)
        } else {
            ctx.addLine(to: base)
        }
        ctx.strokePath()
        // The head's corners are rounded by stroking it at the shaft width; it is shrunk by half of
        // that towards its centre so the outer size stays as computed.
        let centre = CGPoint(x: (tip.x + left.x + right.x) / 3, y: (tip.y + left.y + right.y) / 3)
        func shrink(_ p: CGPoint) -> CGPoint {
            let d = hypot(p.x - centre.x, p.y - centre.y)
            guard d > w else { return p }
            let f = (d - w / 2) / d
            return CGPoint(x: centre.x + (p.x - centre.x) * f, y: centre.y + (p.y - centre.y) * f)
        }
        ctx.move(to: shrink(tip))
        ctx.addLine(to: shrink(left))
        ctx.addLine(to: shrink(right))
        ctx.closePath()
        ctx.drawPath(using: .fillStroke)
    }

    /// Text centred in `rect`, one CTLine per line.
    static func drawLines(_ a: Annotation, in rect: CGRect, color: CGColor, in ctx: CGContext) {
        let lines = a.textLines()
        guard !lines.isEmpty else { return }
        let lineHeight = lines[0].ascent + lines[0].descent
        var y = rect.midY - lineHeight * CGFloat(lines.count) / 2
        for item in lines {
            ctx.saveGState()
            let x = a.kind == .step ? rect.midX - item.width / 2 : rect.minX + a.labelPadding.width
            ctx.translateBy(x: x, y: y + item.ascent)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = .identity
            ctx.setFillColor(color)
            drawLine(item.line, color: color, in: ctx)
            ctx.restoreGState()
            y += lineHeight
        }
    }

    /// CTLineDraw takes the colour from the attributes; the line is rebuilt with it.
    private static func drawLine(_ line: CTLine, color: CGColor, in ctx: CGContext) {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as? [CFString: Any] ?? [:]
            guard let fontValue = attributes[kCTFontAttributeName] else { continue }
            let font = fontValue as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            ctx.setFillColor(color)
            CTFontDrawGlyphs(font, glyphs, positions, count, ctx)
        }
    }

    // MARK: Selection

    static func drawSelection(_ a: Annotation, in ctx: CGContext, scale s: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let border = a.color == .white || a.kind.isEffect ? PaletteColor.black.cgColor() : a.color.cgColor()
        let handles = a.handles
        if handles.isEmpty {
            // Text and steps: an outline around the object.
            ctx.setStrokeColor(border)
            ctx.setLineWidth(EditorMetrics.handleBorder * s)
            let r = a.bounds.insetBy(dx: -3 * s, dy: -3 * s)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 4 * s, cornerHeight: 4 * s, transform: nil))
            ctx.strokePath()
            return
        }
        let size = EditorMetrics.handleSize * s
        for point in handles.values {
            let r = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                .insetBy(dx: EditorMetrics.handleBorder * s / 2, dy: EditorMetrics.handleBorder * s / 2)
            let path = CGPath(roundedRect: r, cornerWidth: EditorMetrics.handleRadius * s, cornerHeight: EditorMetrics.handleRadius * s, transform: nil)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(border)
            ctx.setLineWidth(EditorMetrics.handleBorder * s)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }
}
