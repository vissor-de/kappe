// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A measured distance: a straight line between two display-local points.
public struct MeasureGuide: Equatable, Sendable {
    public var start: CGPoint
    public var end: CGPoint

    public init(start: CGPoint, end: CGPoint) {
        self.start = start
        self.end = end
    }

    public var dx: CGFloat { abs(end.x - start.x) }
    public var dy: CGFloat { abs(end.y - start.y) }
    public var isHorizontal: Bool { dy == 0 }
    public var isVertical: Bool { dx == 0 }

    /// "43" for a straight line, "240 × 32" for a slanted one (its width and height).
    public var label: String {
        if isVertical { return MeasureMath.number(dy) }
        if isHorizontal { return MeasureMath.number(dx) }
        return "\(MeasureMath.number(dx)) × \(MeasureMath.number(dy))"
    }

    /// What a click copies: "16 pt" or "240 × 32".
    public var copyValue: String { isHorizontal || isVertical ? "\(label) pt" : label }
}

public enum MeasureMath {
    /// Points as shown: whole numbers plain, others to one decimal ("12.5" at 2x).
    public static func number(_ v: CGFloat) -> String {
        let tenths = (v * 10).rounded()
        if tenths.truncatingRemainder(dividingBy: 10) == 0 { return String(Int(tenths / 10)) }
        return String(format: "%.1f", tenths / 10)
    }

    /// "324 × 434".
    public static func size(_ s: CGSize) -> String { "\(number(s.width)) × \(number(s.height))" }

    /// A point moved onto the pixel grid (the top-left corner of the pixel under it): at 2x half points.
    public static func onPixelGrid(_ p: CGPoint, scale: CGFloat) -> CGPoint {
        guard scale > 0 else { return p }
        return CGPoint(x: (p.x * scale).rounded(.down) / scale, y: (p.y * scale).rounded(.down) / scale)
    }

    /// Shift: the end moves onto the horizontal or vertical line through `start`, whichever is closer.
    public static func axisLocked(from start: CGPoint, to end: CGPoint) -> CGPoint {
        abs(end.x - start.x) >= abs(end.y - start.y) ? CGPoint(x: end.x, y: start.y) : CGPoint(x: start.x, y: end.y)
    }

    /// Gaps between two elements' facing edges: a horizontal guide when they are side by side, a vertical one
    /// when one is above the other. Each guide runs through the middle of the span they share (or of `a`).
    public static func spacing(between a: CGRect, and b: CGRect) -> [MeasureGuide] {
        var guides: [MeasureGuide] = []
        let y = sharedMiddle(a.minY, a.maxY, b.minY, b.maxY)
        if b.minX >= a.maxX {
            guides.append(MeasureGuide(start: CGPoint(x: a.maxX, y: y), end: CGPoint(x: b.minX, y: y)))
        } else if a.minX >= b.maxX {
            guides.append(MeasureGuide(start: CGPoint(x: b.maxX, y: y), end: CGPoint(x: a.minX, y: y)))
        }
        let x = sharedMiddle(a.minX, a.maxX, b.minX, b.maxX)
        if b.minY >= a.maxY {
            guides.append(MeasureGuide(start: CGPoint(x: x, y: a.maxY), end: CGPoint(x: x, y: b.minY)))
        } else if a.minY >= b.maxY {
            guides.append(MeasureGuide(start: CGPoint(x: x, y: b.maxY), end: CGPoint(x: x, y: a.minY)))
        }
        // Nested or overlapping elements: the distances between their matching edges.
        if guides.isEmpty, a != b {
            let outer = a.contains(b) ? a : b.contains(a) ? b : nil
            if let outer {
                let inner = outer == a ? b : a
                let mx = inner.midX, my = inner.midY
                let candidates = [
                    MeasureGuide(start: CGPoint(x: mx, y: outer.minY), end: CGPoint(x: mx, y: inner.minY)),
                    MeasureGuide(start: CGPoint(x: inner.maxX, y: my), end: CGPoint(x: outer.maxX, y: my)),
                    MeasureGuide(start: CGPoint(x: mx, y: inner.maxY), end: CGPoint(x: mx, y: outer.maxY)),
                    MeasureGuide(start: CGPoint(x: outer.minX, y: my), end: CGPoint(x: inner.minX, y: my)),
                ]
                guides = candidates.filter { $0.dx > 0 || $0.dy > 0 }
            }
        }
        return guides
    }

    private static func sharedMiddle(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> CGFloat {
        let lo = max(a0, b0), hi = min(a1, b1)
        return hi > lo ? (lo + hi) / 2 : (a0 + a1) / 2
    }

    /// The copy value of several guides: one "43 pt", two (a horizontal and a vertical) "43 × 70".
    public static func copyValue(_ guides: [MeasureGuide]) -> String? {
        let h = guides.first { $0.isHorizontal }, v = guides.first { $0.isVertical }
        if let h, let v { return "\(number(h.dx)) × \(number(v.dy))" }
        return (h ?? v ?? guides.first)?.copyValue
    }
}

/// Finds edges in the frozen frame by colour, for "Hover: measure to edges".
public enum EdgeScanner {
    /// Largest per-channel difference (0–255) still counted as the same colour.
    public static let tolerance = 16

    /// Index of the first colour that differs from `colours[0]` by more than `tolerance`.
    public static func firstChange(in colours: [RGBColour], tolerance: Int = tolerance) -> Int? {
        guard let first = colours.first else { return nil }
        return colours.firstIndex { differs($0, first, tolerance) }
    }

    static func differs(_ a: RGBColour, _ b: RGBColour, _ tolerance: Int) -> Bool {
        abs(Int(a.red) - Int(b.red)) > tolerance || abs(Int(a.green) - Int(b.green)) > tolerance
            || abs(Int(a.blue) - Int(b.blue)) > tolerance
    }

    public enum Direction: CaseIterable, Sendable { case up, left, down, right }

    /// Pixels from `start` (included) towards the image edge in `direction`, at most `limit`.
    public static func strip(from start: PixelPoint, _ direction: Direction, imageSize: CGSize, limit: Int = 4096) -> CGRect? {
        let w = Int(imageSize.width), h = Int(imageSize.height)
        guard start.x >= 0, start.y >= 0, start.x < w, start.y < h else { return nil }
        switch direction {
        case .up:
            let n = min(start.y + 1, limit)
            return CGRect(x: start.x, y: start.y - n + 1, width: 1, height: n)
        case .down:
            return CGRect(x: start.x, y: start.y, width: 1, height: min(h - start.y, limit))
        case .left:
            let n = min(start.x + 1, limit)
            return CGRect(x: start.x - n + 1, y: start.y, width: n, height: 1)
        case .right:
            return CGRect(x: start.x, y: start.y, width: min(w - start.x, limit), height: 1)
        }
    }

    /// Pixels from `start` to the first colour change in `direction`: the number of same-coloured pixels,
    /// or nil when the colour runs to the image edge.
    public static func run(in sampler: FrameSampler, from start: PixelPoint, _ direction: Direction) -> Int? {
        guard let rect = strip(from: start, direction, imageSize: sampler.size) else { return nil }
        var colours = sampler.pixels(in: rect)
        if direction == .up || direction == .left { colours.reverse() }   // nearest first
        return firstChange(in: colours)
    }

    /// The span of same-coloured pixels around `cursor` (pixel units): left, right, up and down edges as
    /// boundaries between pixels. Nil sides ran to the image edge.
    public static func box(in sampler: FrameSampler, around cursor: PixelPoint) -> (minX: Int?, maxX: Int?, minY: Int?, maxY: Int?) {
        let left = run(in: sampler, from: cursor, .left).map { cursor.x - $0 + 1 }
        let right = run(in: sampler, from: cursor, .right).map { cursor.x + $0 }
        let up = run(in: sampler, from: cursor, .up).map { cursor.y - $0 + 1 }
        let down = run(in: sampler, from: cursor, .down).map { cursor.y + $0 }
        return (left, right, up, down)
    }
}
