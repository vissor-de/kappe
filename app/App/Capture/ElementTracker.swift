// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeTools

/// The UI elements under the pointer for one capture session, from the Accessibility API. Lookups run off
/// the main thread, at most one every 30 ms, always for the latest pointer position. No permission, an
/// app that reports nothing or a timeout all give no levels: the overlay then behaves as without snapping.
@MainActor
final class ElementTracker {
    static let interval: Duration = .milliseconds(30)

    private let locator = ElementLocator(excludingPID: getpid())
    private(set) var levels: [ElementLevel] = []
    /// Scroll wheel, ↑/↓ or [ ] move through the levels; 0 is the smallest element.
    private(set) var index = 0
    var onChange: () -> Void = {}
    private var pending: CGPoint?
    private var running = false

    var current: ElementLevel? { levels.isEmpty ? nil : levels[min(index, levels.count - 1)] }

    /// Looks up the elements at a global point (top-left origin).
    func request(_ point: CGPoint) {
        pending = point
        guard !running else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while let point = pending {
            pending = nil
            let started = ContinuousClock.now
            let found = await locator.levels(at: point)
            apply(found)
            let wait = Self.interval - (ContinuousClock.now - started)
            if wait > .zero { try? await Task.sleep(for: wait) }
        }
        running = false
    }

    private func apply(_ found: [ElementLevel]) {
        let sameElement = found.first?.frame == levels.first?.frame
        guard found != levels else { return }
        levels = found
        index = sameElement ? min(index, max(0, found.count - 1)) : 0
        onChange()
    }

    /// +1: the next larger element, -1: the next smaller one.
    func step(_ delta: Int) {
        let next = SnapLevels.move(index, by: delta, count: levels.count)
        guard next != index else { return }
        index = next
        onChange()
    }

    func clear() {
        pending = nil
        guard !levels.isEmpty else { return }
        levels = []
        index = 0
        onChange()
    }
}

/// What the measure tool draws on one display (Tool-measure.png), in display-local points.
struct MeasureScene: Equatable {
    /// The hovered element, or the first one while ⌥ is held.
    var solid: CGRect?
    /// The second element while ⌥ is held.
    var dashed: CGRect?
    var guides: [MeasureGuide] = []
    /// "324 × 434" under the solid element.
    var sizeLabel: String?
    /// What a click copies.
    var copyValue: String?

    static let empty = MeasureScene()
}

/// Tool-measure.png values: everything in rose (#F43F72), 1.5 pt lines, 12 pt end caps, labels 12/600 white
/// on rose with padding 4/8 and radius 6.
enum MeasureStyle {
    static let rose = NSColor(hex: 0xF43F72)
    static let line: CGFloat = 1.5
    static let cap: CGFloat = 12
    static let labelPadding = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
    static let labelRadius: CGFloat = 6
    /// Label centre 24 pt above a horizontal guide.
    static let labelAbove: CGFloat = 24
    /// Label 21 pt right of a vertical guide (its centre 36 pt right for "70").
    static let labelBeside: CGFloat = 21
    /// Size label centre 22 pt below the element.
    static let sizeBelow: CGFloat = 22
    static let dash: [CGFloat] = [4.5, 4.5]
}

/// Draws a MeasureScene. Clicks pass through to the overlay view.
final class MeasureView: NSView {
    var scene: MeasureScene = .empty { didSet { if scene != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let s = MeasureStyle.self
        ctx.setStrokeColor(s.rose.cgColor)
        ctx.setFillColor(s.rose.cgColor)
        ctx.setLineWidth(s.line)
        if let solid = scene.solid {
            ctx.stroke(solid.insetBy(dx: s.line / 2, dy: s.line / 2))
        }
        if let dashed = scene.dashed {
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: s.dash)
            ctx.stroke(dashed.insetBy(dx: s.line / 2, dy: s.line / 2))
            ctx.restoreGState()
        }
        for guide in scene.guides { draw(guide, in: ctx) }
        if let solid = scene.solid, let text = scene.sizeLabel {
            let size = labelSize(text)
            var centre = CGPoint(x: solid.midX, y: solid.maxY + s.sizeBelow)
            if centre.y + size.height / 2 > bounds.maxY { centre.y = solid.minY - s.sizeBelow }
            if centre.y - size.height / 2 < bounds.minY { centre.y = solid.maxY - s.sizeBelow }
            drawLabel(text, centre: centre, in: ctx)
        }
    }

    private func draw(_ guide: MeasureGuide, in ctx: CGContext) {
        let s = MeasureStyle.self
        let a = guide.start, b = guide.end
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length > 0 else { return }
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
        // End caps across the line.
        let nx = -(b.y - a.y) / length * s.cap / 2, ny = (b.x - a.x) / length * s.cap / 2
        for p in [a, b] {
            ctx.move(to: CGPoint(x: p.x - nx, y: p.y - ny))
            ctx.addLine(to: CGPoint(x: p.x + nx, y: p.y + ny))
        }
        ctx.strokePath()
        let text = guide.label
        let size = labelSize(text)
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let centre = guide.isVertical
            ? CGPoint(x: mid.x + s.labelBeside + size.width / 2, y: mid.y)
            : CGPoint(x: mid.x, y: mid.y - s.labelAbove)
        drawLabel(text, centre: centre, in: ctx)
    }

    private func run(_ text: String) -> NSAttributedString {
        CaptureDrawing.run(text, .semibold, color: .white)
    }

    private func labelSize(_ text: String) -> CGSize {
        let p = MeasureStyle.labelPadding
        let font = CaptureStyle.geist(.semibold, 12)
        return CGSize(width: ceil(run(text).size().width) + p.left + p.right,
                      height: font.ascender - font.descender + font.leading + p.top + p.bottom)   // 15.6 + 8, as the design
    }

    private func drawLabel(_ text: String, centre: CGPoint, in ctx: CGContext) {
        let s = MeasureStyle.self
        let size = labelSize(text)
        var rect = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
        rect.origin.x = min(max(bounds.minX, rect.minX), bounds.maxX - rect.width).rounded()
        rect.origin.y = min(max(bounds.minY, rect.minY), bounds.maxY - rect.height).rounded()
        ctx.setFillColor(s.rose.cgColor)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: s.labelRadius, cornerHeight: s.labelRadius, transform: nil))
        ctx.fillPath()
        let r = run(text)
        r.draw(at: CGPoint(x: rect.minX + s.labelPadding.left, y: rect.minY + (rect.height - r.size().height) / 2))
    }
}
