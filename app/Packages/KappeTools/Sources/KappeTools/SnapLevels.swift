// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// One UI element the overlay can snap to: its frame in global points (top-left origin, as
/// CGDisplayBounds and the Accessibility API use) and a short label (title or role).
public struct ElementLevel: Equatable, Sendable {
    public var frame: CGRect
    public var label: String

    public init(frame: CGRect, label: String) {
        self.frame = frame
        self.label = label
    }
}

/// Builds the snap levels from the element under the cursor and its ancestors.
public enum SnapLevels {
    /// `chain`: the element under the cursor first, then each parent up to its window (the last entry when
    /// present). Frames that are empty or not inside `window` are dropped; a frame equal to one already kept
    /// counts once (the inner element's label wins). Result: smallest to largest.
    public static func stack(_ chain: [ElementLevel], window: CGRect?) -> [ElementLevel] {
        var levels: [ElementLevel] = []
        for item in chain {
            let f = item.frame.standardized
            guard f.width >= 1, f.height >= 1, f.minX.isFinite, f.minY.isFinite else { continue }
            if let window, !window.insetBy(dx: -1, dy: -1).contains(f) { continue }
            if levels.contains(where: { same($0.frame, f) }) { continue }
            levels.append(ElementLevel(frame: f, label: item.label))
        }
        return levels
    }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    /// A level index moved by `step` (+1 larger, -1 smaller), kept inside the stack.
    public static func move(_ index: Int, by step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, index + step), count - 1)
    }

    /// "Frame", "Button", or the element's title: AX roles without the prefix when there is nothing better.
    public static func label(title: String?, roleDescription: String?, role: String?) -> String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t.count > 40 ? String(t.prefix(39)) + "…" : t
        }
        if let d = roleDescription?.trimmingCharacters(in: .whitespaces), !d.isEmpty {
            return d.prefix(1).uppercased() + d.dropFirst()
        }
        if var r = role, !r.isEmpty {
            if r.hasPrefix("AX") { r.removeFirst(2) }
            return r
        }
        return "Element"
    }
}

/// Selection edges pull to nearby element edges while dragging.
public enum EdgeSnap {
    public static let threshold: CGFloat = 6

    /// The candidate nearest to `value` within `threshold`, else `value`.
    public static func snap(_ value: CGFloat, to candidates: [CGFloat], threshold: CGFloat = threshold) -> CGFloat {
        var best = value, distance = threshold
        for c in candidates where abs(c - value) <= distance {
            distance = abs(c - value)
            best = c
        }
        return best
    }

    /// `point` with x and y pulled to the vertical and horizontal edges of `frames`.
    public static func snap(_ point: CGPoint, to frames: [CGRect], threshold: CGFloat = threshold) -> CGPoint {
        guard !frames.isEmpty else { return point }
        return CGPoint(x: snap(point.x, to: frames.flatMap { [$0.minX, $0.maxX] }, threshold: threshold),
                       y: snap(point.y, to: frames.flatMap { [$0.minY, $0.maxY] }, threshold: threshold))
    }
}
