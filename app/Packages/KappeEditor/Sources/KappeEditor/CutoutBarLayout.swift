// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// Where Cut out puts the size label ("Subject, 300 × 488") and the action bar for the selected subject
/// (Cutout-select-light.png), in the visible canvas's coordinates: screen points, origin top left, y down.
/// Both keep their screen size at any zoom; only the subject's rectangle follows the zoom.
///
/// - Below the subject: the label 14 pt under the subject's bounds, the bar 10 pt under the label, both
///   left-aligned with the subject.
/// - When that would leave the visible canvas at the bottom: above the subject, mirrored (the bar on top,
///   the label 10 pt under it, 14 pt above the subject).
/// - Shifted left when it would leave at the right, and kept at least 12 pt inside every edge, even when the
///   subject itself is partly or wholly scrolled out of view.
public enum CutoutBarLayout {
    /// Subject bounds to label (Cutout-select-light.html: 356 → 370).
    public static let labelGap: CGFloat = 14
    /// Label to bar (370 + 22 → 402).
    public static let barGap: CGFloat = 10
    /// The least distance to the visible canvas's edges.
    public static let margin: CGFloat = 12

    public struct Placement: Equatable, Sendable {
        public var label: CGRect
        public var bar: CGRect
        /// Above the subject (bar first) instead of below it.
        public var above: Bool
    }

    /// `subject`: the subject's bounds; `visible`: the part of the canvas that can hold the bar (the scroll
    /// view's bounds, less any bar along its bottom).
    public static func place(subject: CGRect, label: CGSize, bar: CGSize, visible: CGRect) -> Placement {
        let inner = visible.insetBy(dx: margin, dy: margin)
        let height = label.height + barGap + bar.height
        let width = max(label.width, bar.width)

        let belowTop = subject.maxY + labelGap
        let above = belowTop + height > inner.maxY
        var top = above ? subject.minY - labelGap - height : belowTop
        // Fully inside: the bottom edge first, then the top edge wins when there is not room for both.
        top = max(min(top, inner.maxY - height), inner.minY)
        let x = max(min(subject.minX, inner.maxX - width), inner.minX)

        let labelY = above ? top + bar.height + barGap : top
        let barY = above ? top : top + label.height + barGap
        return Placement(label: CGRect(x: x.rounded(), y: labelY.rounded(), width: label.width, height: label.height),
                         bar: CGRect(x: x.rounded(), y: barY.rounded(), width: bar.width, height: bar.height),
                         above: above)
    }
}
