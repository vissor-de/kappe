// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreText
import Foundation

/// Sizes from Editor-light.png, in points at 100 %.
public enum EditorMetrics {
    /// Numbered step: a 26 pt circle with a 13 pt semibold number.
    public static let stepDiameter: CGFloat = 26
    public static let stepFontSize: CGFloat = 13
    /// Text label: 7 pt above and below, 12 pt at the sides, 8 pt corners, all at 13 pt text
    /// (scaled with the text size).
    public static let labelPadding = CGSize(width: 12, height: 7)
    public static let labelRadius: CGFloat = 8
    /// Rectangle corners.
    public static let rectangleRadius: CGFloat = 8
    /// Highlighter fill opacity (the Library's search mark uses the same .45).
    public static let highlighterAlpha: CGFloat = 0.45
    /// Selection handles: 9 pt squares, 2 pt corners, 1.5 pt border in the object's colour, white fill.
    public static let handleSize: CGFloat = 9
    public static let handleRadius: CGFloat = 2
    public static let handleBorder: CGFloat = 1.5
}

public enum Handle: Hashable, Sendable {
    case start, end, control
    case topLeft, topRight, bottomLeft, bottomRight
}

public extension Annotation {
    // MARK: Text

    /// Semibold Geist as in the design, or the system's semibold font where Geist is not registered.
    static func labelFont(size: CGFloat) -> CTFont {
        let geist = CTFontCreateWithName("Geist-SemiBold" as CFString, size, nil)
        if (CTFontCopyPostScriptName(geist) as String) == "Geist-SemiBold" { return geist }
        let traits = [kCTFontWeightTrait: 0.3] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    var textPoints: CGFloat { kind == .step ? EditorMetrics.stepFontSize : (fontSize ?? .small).points }

    /// Lines of the label text and their typographic sizes.
    func textLines() -> [(line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat)] {
        let font = Self.labelFont(size: textPoints)
        let raw = kind == .step ? String(number ?? 0) : (text ?? "")
        let parts = raw.isEmpty ? [" "] : raw.components(separatedBy: "\n").map { $0.isEmpty ? " " : $0 }
        return parts.map { part in
            let attributed = NSAttributedString(string: part, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
            let line = CTLineCreateWithAttributedString(attributed)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            return (line, width, ascent, descent)
        }
    }

    /// Text label padding at this text size.
    var labelPadding: CGSize {
        let f = textPoints / EditorMetrics.stepFontSize
        return CGSize(width: EditorMetrics.labelPadding.width * f, height: EditorMetrics.labelPadding.height * f)
    }

    // MARK: Bounds

    /// The area the object covers, in image points (strokes included).
    var bounds: CGRect {
        switch kind {
        case .step:
            let r = EditorMetrics.stepDiameter / 2
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .text:
            let lines = textLines()
            let pad = labelPadding
            let lineHeight = (lines.first.map { $0.ascent + $0.descent } ?? textPoints) * 1.0
            let width = (lines.map(\.width).max() ?? 0) + pad.width * 2
            let height = lineHeight * CGFloat(lines.count) + pad.height * 2
            return CGRect(x: start.x, y: start.y, width: width.rounded(.up), height: height.rounded(.up))
        case .rectangle, .ellipse, .highlighter, .blur, .pixelate, .solid:
            return rect
        case .arrow, .line:
            var points = [start, end]
            if arrowStyle == .curved, kind == .arrow, let control { points.append(control) }
            let xs = points.map(\.x), ys = points.map(\.y)
            let pad = width.points(for: kind) * (kind == .arrow ? 4 : 1)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .insetBy(dx: -pad, dy: -pad)
        }
    }

    /// Default control point of a curved arrow: the midpoint, bent sideways by a fifth of the length.
    static func defaultControl(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let dx = b.x - a.x, dy = b.y - a.y
        return CGPoint(x: mid.x - dy * 0.2, y: mid.y + dx * 0.2)
    }

    var curveControl: CGPoint { control ?? Self.defaultControl(from: start, to: end) }

    // MARK: Handles

    /// Handles a selected object shows. Text and steps have none: they move, and their size follows the text.
    var handles: [Handle: CGPoint] {
        switch kind {
        case .arrow:
            var h: [Handle: CGPoint] = [.start: start, .end: end]
            if arrowStyle == .curved { h[.control] = curveControl }
            return h
        case .line:
            return [.start: start, .end: end]
        case .rectangle, .ellipse, .highlighter, .blur, .pixelate, .solid:
            let r = rect
            return [.topLeft: CGPoint(x: r.minX, y: r.minY), .topRight: CGPoint(x: r.maxX, y: r.minY),
                    .bottomLeft: CGPoint(x: r.minX, y: r.maxY), .bottomRight: CGPoint(x: r.maxX, y: r.maxY)]
        case .text, .step:
            return [:]
        }
    }

    /// Moves one handle to `point`. Shift (`constrain`) keeps lines at 45° steps and boxes square.
    mutating func move(_ handle: Handle, to point: CGPoint, constrain: Bool) {
        switch handle {
        case .start:
            start = constrain ? Geometry.constrainAngle(from: end, to: point) : point
        case .end:
            end = constrain ? Geometry.constrainAngle(from: start, to: point) : point
        case .control:
            control = point
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let r = rect
            let anchor: CGPoint = switch handle {
            case .topLeft: CGPoint(x: r.maxX, y: r.maxY)
            case .topRight: CGPoint(x: r.minX, y: r.maxY)
            case .bottomLeft: CGPoint(x: r.maxX, y: r.minY)
            default: CGPoint(x: r.minX, y: r.minY)
            }
            start = anchor
            end = constrain ? Geometry.constrainSquare(from: anchor, to: point) : point
        }
    }

    // MARK: Hit testing

    /// Whether `point` touches the object, `tolerance` points around thin strokes.
    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .arrow, .line:
            let reach = width.points(for: kind) / 2 + tolerance
            if kind == .arrow, arrowStyle == .curved {
                return Geometry.distance(from: point, toQuadFrom: start, control: curveControl, to: end) <= reach
            }
            return Geometry.distance(from: point, toSegment: start, end) <= reach
        case .rectangle, .ellipse, .highlighter, .text, .blur, .pixelate, .solid:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .step:
            let r = EditorMetrics.stepDiameter / 2 + tolerance
            return hypot(point.x - start.x, point.y - start.y) <= r
        }
    }
}

public enum Geometry {
    /// `point` snapped so the line from `origin` runs at a multiple of 45°.
    public static func constrainAngle(from origin: CGPoint, to point: CGPoint) -> CGPoint {
        let dx = point.x - origin.x, dy = point.y - origin.y
        let length = hypot(dx, dy)
        guard length > 0 else { return point }
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(x: origin.x + cos(angle) * length, y: origin.y + sin(angle) * length)
    }

    /// The corner opposite `origin` of a square: the larger side wins, the drag direction is kept.
    public static func constrainSquare(from origin: CGPoint, to point: CGPoint) -> CGPoint {
        let dx = point.x - origin.x, dy = point.y - origin.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: origin.x + (dx < 0 ? -side : side), y: origin.y + (dy < 0 ? -side : side))
    }

    public static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func quad(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    public static func distance(from p: CGPoint, toQuadFrom a: CGPoint, control c: CGPoint, to b: CGPoint) -> CGFloat {
        var best = CGFloat.greatestFiniteMagnitude
        var previous = a
        for i in 1...32 {
            let next = quad(a, c, b, CGFloat(i) / 32)
            best = min(best, distance(from: p, toSegment: previous, next))
            previous = next
        }
        return best
    }
}
