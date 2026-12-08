// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeTools

/// Values of the colour picker loupe and panel (Tool-colour.png). Region capture has no magnifier.
enum MagnifierStyle {
    static let colourBackground = NSColor(white: 0, alpha: 0.18)
    static let outlineInner = CaptureStyle.surface           // #2C2C2E
    static let panelWidth: CGFloat = 300
    static let panelPadding: CGFloat = 16
    /// Content inset from the panel's outer edge: the 1 pt border, then the 16 pt padding (the design's
    /// 300 pt width includes the border).
    static let panelInset: CGFloat = 1 + panelPadding
    static let panelRadius: CGFloat = 14
    static let panelGap: CGFloat = 14
    static let sectionPadding: CGFloat = 12
    static let rowGap: CGFloat = 8
    static let swatch: CGFloat = 40
    static let swatchRadius: CGFloat = 10
    static let headerGap: CGFloat = 12
    static let headerLineHeight: CGFloat = 24
    static let recentSwatch: CGFloat = 22
    static let recentSwatchRadius: CGFloat = 6
    static let recentGap: CGFloat = 6
    static let line = NSColor(white: 1, alpha: 0.08)
    static let recentBorder = NSColor(white: 1, alpha: 0.12)
    /// The rows under the header, in design order.
    static let rows: [ColourFormat] = [.rgb, .hsl, .swiftUI]

    /// Geist's natural line (1.3 × size: 15.6 at 12 pt), not rounded, as CSS "normal".
    static func lineHeight(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }

    /// "x 940, y 576": display-local points.
    static func coordinates(_ p: CGPoint) -> String {
        "x \(Int(p.x.rounded(.down))), y \(Int(p.y.rounded(.down)))"
    }
}

extension RGBColour {
    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}

/// The colour picker's round pixel grid.
enum LensDrawing {
    static func draw(_ lens: MagnifierLayout.Lens, cells: [RGBColour?], at origin: CGPoint, background: NSColor,
                     in ctx: CGContext) {
        let inner = CGRect(x: origin.x + lens.border, y: origin.y + lens.border, width: lens.diameter, height: lens.diameter)
        ctx.saveGState()
        ctx.addEllipse(in: inner)
        ctx.clip()
        ctx.setFillColor(background.cgColor)
        ctx.fill(inner)
        let step = lens.cellSize + 1
        for row in 0..<lens.cells {
            for col in 0..<lens.cells {
                guard row * lens.cells + col < cells.count, let colour = cells[row * lens.cells + col] else { continue }
                ctx.setFillColor(colour.cgColor)
                ctx.fill(CGRect(x: inner.minX + CGFloat(col) * step, y: inner.minY + CGFloat(row) * step,
                                width: lens.cellSize, height: lens.cellSize))
            }
        }
        // Centre pixel outline: 2 pt inside its box, then a 1 pt light outline outside it.
        let box = CGRect(x: inner.midX - lens.outline / 2, y: inner.midY - lens.outline / 2, width: lens.outline, height: lens.outline)
        ctx.setLineWidth(2)
        ctx.setStrokeColor(MagnifierStyle.outlineInner.cgColor)
        ctx.stroke(box.insetBy(dx: 1, dy: 1))
        ctx.setLineWidth(1)
        ctx.setStrokeColor(CaptureStyle.text.cgColor)
        ctx.stroke(box.insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()
        ctx.setLineWidth(lens.border)
        ctx.setStrokeColor(CaptureStyle.text.cgColor)
        ctx.strokeEllipse(in: CGRect(x: origin.x, y: origin.y, width: lens.outerSize, height: lens.outerSize)
            .insetBy(dx: lens.border / 2, dy: lens.border / 2))
    }
}

/// Tool-colour.png: the loupe centred on the cursor.
final class ColourLoupeView: NSView {
    var cells: [RGBColour?] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        LensDrawing.draw(MagnifierLayout.colour, cells: cells, at: .zero, background: MagnifierStyle.colourBackground, in: ctx)
    }
}

/// Tool-colour.png: the panel beside the loupe. The colour under the cursor in large, its coordinates,
/// the RGB, HSL and SwiftUI rows, and the recent colours (only once there are some).
final class ColourPanelView: NSView {
    private var colour: RGBColour?
    private var coordinates = ""
    private var history: [RGBColour] = []

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static var smallFont: NSFont { CaptureStyle.geist(.regular, 12) }

    func update(colour: RGBColour?, coordinates: String, history: [RGBColour]) -> CGSize {
        self.colour = colour
        self.coordinates = coordinates
        self.history = history
        needsDisplay = true
        return CGSize(width: MagnifierStyle.panelWidth, height: panelLayout().height)
    }

    private struct Layout {
        var header: CGRect
        var rowsTop: CGFloat
        var recentTop: CGFloat?
        var height: CGFloat
    }

    private var headerHeight: CGFloat {
        max(MagnifierStyle.swatch, MagnifierStyle.headerLineHeight + 2 + MagnifierStyle.lineHeight(Self.smallFont))
    }

    private func panelLayout() -> Layout {
        let s = MagnifierStyle.self
        let line = s.lineHeight(Self.smallFont)
        let header = CGRect(x: s.panelInset, y: s.panelInset, width: s.panelWidth - 2 * s.panelInset, height: headerHeight)
        let rowsTop = header.maxY + s.panelGap
        var bottom = rowsTop + 1 + s.sectionPadding + CGFloat(s.rows.count) * line + CGFloat(s.rows.count - 1) * s.rowGap
        var recentTop: CGFloat?
        if !history.isEmpty {
            recentTop = bottom + s.panelGap
            bottom = recentTop! + 1 + s.sectionPadding + line + s.rowGap + s.recentSwatch + 2
        }
        return Layout(header: header, rowsTop: rowsTop, recentTop: recentTop, height: ceil(bottom + s.panelInset))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let s = MagnifierStyle.self
        let l = panelLayout()
        let panel = CGRect(x: 0, y: 0, width: s.panelWidth, height: l.height)
        let shape = CGPath(roundedRect: panel.insetBy(dx: 0.5, dy: 0.5), cornerWidth: s.panelRadius - 0.5,
                           cornerHeight: s.panelRadius - 0.5, transform: nil)
        ctx.setFillColor(CaptureStyle.surface.withAlphaComponent(CaptureStyle.panelOpacity).cgColor)
        ctx.addPath(shape)
        ctx.fillPath()
        ctx.setStrokeColor(s.line.cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(shape)
        ctx.strokePath()

        // Header: 40 pt swatch, hex 20/24 semibold, coordinates 12.
        let swatch = CGRect(x: l.header.minX, y: l.header.minY + (l.header.height - s.swatch) / 2, width: s.swatch, height: s.swatch)
        if let colour {
            ctx.setFillColor(colour.cgColor)
            ctx.addPath(CGPath(roundedRect: swatch, cornerWidth: s.swatchRadius, cornerHeight: s.swatchRadius, transform: nil))
            ctx.fillPath()
        }
        let hex = CaptureDrawing.run(colour?.hex ?? "", .semibold, color: CaptureStyle.text, size: 20)
        let coord = CaptureDrawing.run(coordinates, .regular, color: CaptureStyle.secondary)
        let small = s.lineHeight(Self.smallFont)
        let textHeight = s.headerLineHeight + 2 + small
        let tx = swatch.maxX + s.headerGap
        let ty = l.header.minY + (l.header.height - textHeight) / 2
        hex.draw(at: CGPoint(x: tx, y: ty + (s.headerLineHeight - hex.size().height) / 2))
        coord.draw(at: CGPoint(x: tx, y: ty + s.headerLineHeight + 2 + (small - coord.size().height) / 2))

        // Formats: label left in the secondary colour, value right in 500.
        divider(at: l.rowsTop, in: ctx)
        var y = l.rowsTop + 1 + s.sectionPadding
        let left = s.panelInset, right = s.panelWidth - s.panelInset
        for format in s.rows {
            let label = CaptureDrawing.run(format.title, .regular, color: CaptureStyle.secondary)
            let value = CaptureDrawing.run(colour?.formatted(format) ?? "", .medium, color: CaptureStyle.text)
            label.draw(at: CGPoint(x: left, y: y + (small - label.size().height) / 2))
            value.draw(at: CGPoint(x: right - ceil(value.size().width), y: y + (small - value.size().height) / 2))
            y += small + s.rowGap
        }

        // Recent: up to 8 swatches, newest first; each a 22 pt fill inside a 1 pt border.
        if let top = l.recentTop {
            divider(at: top, in: ctx)
            let label = CaptureDrawing.run("Recent", .regular, color: CaptureStyle.secondary)
            let ly = top + 1 + s.sectionPadding
            label.draw(at: CGPoint(x: left, y: ly + (small - label.size().height) / 2))
            var x = left
            let sy = ly + small + s.rowGap
            let side = s.recentSwatch + 2
            for colour in history.prefix(ColourHistory.limit) {
                let r = CGRect(x: x, y: sy, width: side, height: side)
                let path = CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: s.recentSwatchRadius - 0.5,
                                  cornerHeight: s.recentSwatchRadius - 0.5, transform: nil)
                ctx.setFillColor(colour.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(s.recentBorder.cgColor)
                ctx.addPath(path)
                ctx.strokePath()
                x += side + s.recentGap
            }
        }
    }

    private func divider(at y: CGFloat, in ctx: CGContext) {
        let s = MagnifierStyle.self
        ctx.setFillColor(s.line.cgColor)
        ctx.fill(CGRect(x: s.panelInset, y: y, width: s.panelWidth - 2 * s.panelInset, height: 1))
    }
}
