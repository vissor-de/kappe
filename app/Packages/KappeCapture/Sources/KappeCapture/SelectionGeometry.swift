// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// The eight handles of a selection, clockwise from the top-left corner.
public enum SelectionHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    /// Handle position on `rect` (top-left origin, y grows down).
    public func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    var isCorner: Bool { [.topLeft, .topRight, .bottomRight, .bottomLeft].contains(self) }
}

/// Pure maths for the region selection. All rects are in display-local points with a top-left
/// origin; `bounds` is the display (0, 0, width, height). Nothing here can leave its display.
public enum SelectionGeometry {

    // MARK: Create / corner resize

    /// Rect from a fixed anchor to the pointer. `square` keeps width == height (Shift),
    /// `fromCenter` grows symmetrically around the anchor (Option).
    public static func rect(anchor: CGPoint, to point: CGPoint, square: Bool, fromCenter: Bool, in bounds: CGRect) -> CGRect {
        let a = clamp(anchor, to: bounds)
        let p = clamp(point, to: bounds)
        var x = axis(anchor: a.x, to: p.x, fromCenter: fromCenter, lo: bounds.minX, hi: bounds.maxX)
        var y = axis(anchor: a.y, to: p.y, fromCenter: fromCenter, lo: bounds.minY, hi: bounds.maxY)
        if square {
            let side = min(max(x.length, y.length), x.limit, y.limit)
            x = x.with(length: side)
            y = y.with(length: side)
        }
        return CGRect(x: x.start, y: y.start, width: x.length, height: y.length)
    }

    // MARK: Handle resize

    public static func resize(_ original: CGRect, handle: SelectionHandle, to point: CGPoint,
                              square: Bool, fromCenter: Bool, in bounds: CGRect) -> CGRect {
        let o = original.standardized
        if handle.isCorner {
            let opposite: CGPoint = switch handle {
            case .topLeft: CGPoint(x: o.maxX, y: o.maxY)
            case .topRight: CGPoint(x: o.minX, y: o.maxY)
            case .bottomRight: CGPoint(x: o.minX, y: o.minY)
            default: CGPoint(x: o.maxX, y: o.minY)   // bottomLeft
            }
            let anchor = fromCenter ? CGPoint(x: o.midX, y: o.midY) : opposite
            return rect(anchor: anchor, to: point, square: square, fromCenter: fromCenter, in: bounds)
        }

        let p = clamp(point, to: bounds)
        let horizontal = handle == .left || handle == .right
        // Dragged axis: anchored on the opposite edge, or on the centre with Option.
        var dragged: Axis
        var other: Axis
        if horizontal {
            let anchor = fromCenter ? o.midX : (handle == .right ? o.minX : o.maxX)
            dragged = axis(anchor: anchor, to: p.x, fromCenter: fromCenter, lo: bounds.minX, hi: bounds.maxX)
            other = Axis(start: o.minY, length: o.height, anchor: o.midY, positive: true, fromCenter: true,
                         lo: bounds.minY, hi: bounds.maxY)
        } else {
            let anchor = fromCenter ? o.midY : (handle == .bottom ? o.minY : o.maxY)
            dragged = axis(anchor: anchor, to: p.y, fromCenter: fromCenter, lo: bounds.minY, hi: bounds.maxY)
            other = Axis(start: o.minX, length: o.width, anchor: o.midX, positive: true, fromCenter: true,
                         lo: bounds.minX, hi: bounds.maxX)
        }
        if square {
            // The other axis follows, centred on its current middle.
            let side = min(dragged.length, dragged.limit, other.limit)
            dragged = dragged.with(length: side)
            other = other.with(length: side)
        }
        return horizontal
            ? CGRect(x: dragged.start, y: other.start, width: dragged.length, height: other.length)
            : CGRect(x: other.start, y: dragged.start, width: other.length, height: dragged.length)
    }

    // MARK: Move / nudge

    /// Moves the rect by `delta`, keeping its size and keeping it inside `bounds`.
    public static func move(_ rect: CGRect, by delta: CGVector, in bounds: CGRect) -> CGRect {
        let r = rect.standardized
        let w = min(r.width, bounds.width)
        let h = min(r.height, bounds.height)
        let x = min(max(r.minX + delta.dx, bounds.minX), bounds.maxX - w)
        let y = min(max(r.minY + delta.dy, bounds.minY), bounds.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Points to pixels

    /// Pixel rect in the frozen frame for a selection in points. Edges are rounded to whole pixels,
    /// the result is clamped to the image. Nil if nothing is left.
    public static func pixelRect(for selection: CGRect, displaySize: CGSize, imageSize: CGSize) -> CGRect? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let display = CGRect(origin: .zero, size: displaySize)
        let s = selection.standardized.intersection(display)
        guard !s.isNull, s.width > 0, s.height > 0 else { return nil }
        let sx = imageSize.width / displaySize.width
        let sy = imageSize.height / displaySize.height
        let minX = max(0, (s.minX * sx).rounded())
        let minY = max(0, (s.minY * sy).rounded())
        let maxX = min(imageSize.width, (s.maxX * sx).rounded())
        let maxY = min(imageSize.height, (s.maxY * sy).rounded())
        guard maxX - minX >= 1, maxY - minY >= 1 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Pixels per point of a frozen frame (1.0 or 2.0 on today's displays).
    public static func scale(displaySize: CGSize, imageSize: CGSize) -> Double {
        displaySize.width > 0 ? Double(imageSize.width / displaySize.width) : 1
    }

    /// The "W × H" label, in points.
    public static func sizeLabel(for rect: CGRect) -> String {
        "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
    }

    // MARK: Helpers

    public static func clamp(_ p: CGPoint, to b: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, b.minX), b.maxX), y: min(max(p.y, b.minY), b.maxY))
    }

    /// One axis of a selection: where it starts, how long it is, and how long it may become.
    struct Axis {
        var start: CGFloat
        var length: CGFloat
        let anchor: CGFloat
        let positive: Bool
        let fromCenter: Bool
        let lo: CGFloat
        let hi: CGFloat

        /// Largest length that still fits inside lo...hi from this anchor and direction.
        var limit: CGFloat {
            fromCenter ? 2 * min(anchor - lo, hi - anchor) : (positive ? hi - anchor : anchor - lo)
        }

        func with(length newLength: CGFloat) -> Axis {
            var a = self
            a.length = newLength
            if fromCenter { a.start = anchor - newLength / 2 } else { a.start = positive ? anchor : anchor - newLength }
            return a
        }
    }

    static func axis(anchor: CGFloat, to value: CGFloat, fromCenter: Bool, lo: CGFloat, hi: CGFloat) -> Axis {
        let positive = value >= anchor
        let base = Axis(start: anchor, length: 0, anchor: anchor, positive: positive, fromCenter: fromCenter, lo: lo, hi: hi)
        let wanted = fromCenter ? 2 * abs(value - anchor) : abs(value - anchor)
        return base.with(length: min(wanted, base.limit))
    }
}
