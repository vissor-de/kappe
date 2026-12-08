// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// The eight handles of a selected lifted subject: corners and edge midpoints of its selection box.
public enum SubjectHandle: CaseIterable, Hashable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    public var isCorner: Bool { [.topLeft, .topRight, .bottomRight, .bottomLeft].contains(self) }

    /// Where it sits on a rectangle, as fractions of its width and height.
    var unit: CGPoint {
        switch self {
        case .topLeft: CGPoint(x: 0, y: 0)
        case .top: CGPoint(x: 0.5, y: 0)
        case .topRight: CGPoint(x: 1, y: 0)
        case .right: CGPoint(x: 1, y: 0.5)
        case .bottomRight: CGPoint(x: 1, y: 1)
        case .bottom: CGPoint(x: 0.5, y: 1)
        case .bottomLeft: CGPoint(x: 0, y: 1)
        case .left: CGPoint(x: 0, y: 0.5)
        }
    }

    /// The point that stays put while this handle is dragged: the opposite corner, or the opposite edge's midpoint.
    var opposite: SubjectHandle {
        switch self {
        case .topLeft: .bottomRight
        case .top: .bottom
        case .topRight: .bottomLeft
        case .right: .left
        case .bottomRight: .topLeft
        case .bottom: .top
        case .bottomLeft: .topRight
        case .left: .right
        }
    }

    public func point(on r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + r.width * unit.x, y: r.minY + r.height * unit.y)
    }
}

extension SubjectLift {
    /// The handles' centres in image points: on the selection box, `outset` points outside the placed bounds.
    public func handlePoints(scale pixelsPerPoint: Double, outset: CGFloat) -> [SubjectHandle: CGPoint] {
        let box = placedBounds(scale: pixelsPerPoint).insetBy(dx: -outset, dy: -outset)
        return Dictionary(uniqueKeysWithValues: SubjectHandle.allCases.map { ($0, $0.point(on: box)) })
    }

    /// The handle within `tolerance` of `point` (image points), the nearest when several are.
    public func handle(at point: CGPoint, scale pixelsPerPoint: Double, outset: CGFloat, tolerance: CGFloat) -> SubjectHandle? {
        handlePoints(scale: pixelsPerPoint, outset: outset)
            .map { ($0.key, hypot($0.value.x - point.x, $0.value.y - point.y)) }
            .filter { $0.1 <= tolerance }
            .min { $0.1 < $1.1 }?.0
    }

    /// This lift (as it was when the drag began) with `handle` dragged by `delta` image points: a uniform scale
    /// around the opposite corner (corners, along the diagonal) or the opposite edge's midpoint (edges, across
    /// that edge), clamped to 0.1…8. Offset and scale change together so the fixed point stays where it was.
    public func resized(_ handle: SubjectHandle, by delta: CGVector, scale pixelsPerPoint: Double) -> SubjectLift {
        let start = placedBounds(scale: pixelsPerPoint)
        guard start.width > 0, start.height > 0 else { return self }
        let anchor = handle.opposite.point(on: start)
        let grip = handle.point(on: start)
        let target = CGPoint(x: grip.x + delta.dx, y: grip.y + delta.dy)
        let d = CGVector(dx: grip.x - anchor.x, dy: grip.y - anchor.y)
        let factor: CGFloat
        if handle.isCorner {
            // The dragged point projected on the diagonal through the anchor.
            let length = d.dx * d.dx + d.dy * d.dy
            factor = ((target.x - anchor.x) * d.dx + (target.y - anchor.y) * d.dy) / length
        } else if d.dx != 0 {
            factor = (target.x - anchor.x) / d.dx
        } else {
            factor = (target.y - anchor.y) / d.dy
        }
        var next = self
        next.scale = scale * Double(factor)   // clamped by SubjectLift
        let applied = CGFloat(next.scale / scale)
        let size = CGSize(width: start.width * applied, height: start.height * applied)
        // The new bounds keep the anchor's place (its unit position on them is the same as before).
        let u = handle.opposite.unit
        let origin = CGPoint(x: anchor.x - size.width * u.x, y: anchor.y - size.height * u.y)
        let centre = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        let home = bounds(scale: pixelsPerPoint)
        next.offset = CGPoint(x: centre.x - home.midX, y: centre.y - home.midY)
        return next
    }
}

extension LayerList {
    /// `document` with the object `id` dragged in the layer list to before row `gap` (0 = above the first
    /// row, `rows.count - 1` = just above Background, the lowest it can go). Above the Subject row it ends up
    /// in front of the subject, below it behind. The annotations are rebuilt bottom to top: blur, pixelate and
    /// solid areas first (their order kept; they belong to the pixels), the objects behind the subject, then
    /// those in front; `behindCount` covers the first two groups. Unchanged when the move changes nothing.
    public static func move(_ id: UUID, toGap gap: Int, in document: EditDocument) -> EditDocument {
        guard document.lift != nil else { return document }
        let rows = rows(document)
        guard let from = rows.firstIndex(where: { if case .object(id, _) = $0.kind { return true }; return false }) else {
            return document
        }
        var target = min(max(gap, 0), rows.count - 1)
        var order = rows.map(\.kind)
        let moving = order.remove(at: from)
        if from < target { target -= 1 }
        order.insert(moving, at: target)
        guard order != rows.map(\.kind) else { return document }

        let byID = Dictionary(uniqueKeysWithValues: document.annotations.map { ($0.id, $0) })
        func ids(_ kinds: ArraySlice<LayerRow.Kind>) -> [Annotation] {
            kinds.compactMap { if case .object(let id, _) = $0 { return byID[id] }; return nil }
        }
        guard let subject = order.firstIndex(of: .subject) else { return document }
        let front = ids(order[..<subject]).reversed()               // bottom to top
        let behind = ids(order[(subject + 1)...]).reversed()
        let effects = document.annotations.filter(\.kind.isEffect)
        var doc = document
        doc.annotations = effects + behind + front
        doc.lift?.behindCount = effects.count + behind.count
        return doc
    }
}
