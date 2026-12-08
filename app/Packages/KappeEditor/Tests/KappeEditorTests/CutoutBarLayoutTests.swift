// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
@testable import KappeEditor
import Testing

/// Cutout-select-light.html: the subject at 149, 112, 150 × 244 on the canvas, the label (22 pt high) at
/// 149, 370 and the bar (428 × 40) at 149, 402.
@Suite struct CutoutBarLayoutTests {
    let label = CGSize(width: 110, height: 22), bar = CGSize(width: 428, height: 40)
    let subject = CGRect(x: 149, y: 112, width: 150, height: 244)

    @Test func belowTheSubjectAsInTheDesign() {
        let p = CutoutBarLayout.place(subject: subject, label: label, bar: bar, visible: CGRect(x: 0, y: 0, width: 1000, height: 700))
        #expect(!p.above)
        #expect(p.label.origin == CGPoint(x: 149, y: 370))
        #expect(p.bar.origin == CGPoint(x: 149, y: 402))
    }

    @Test func aboveWhenTheBottomIsTooClose() {
        // Below would end at 442 + 12 margin; a 450 pt canvas has no room for it.
        let p = CutoutBarLayout.place(subject: CGRect(x: 149, y: 200, width: 150, height: 156), label: label, bar: bar,
                                      visible: CGRect(x: 0, y: 0, width: 1000, height: 450))
        #expect(p.above)
        #expect(p.label.maxY == CGFloat(186), "\(p.label.maxY - 186)")   // 14 pt above the subject
        #expect(p.bar.maxY == p.label.minY - 10)     // the bar over the label
        #expect(p.bar.minY >= 12)
    }

    @Test func shiftedLeftAtTheRightEdge() {
        let visible = CGRect(x: 0, y: 0, width: 600, height: 700)
        let p = CutoutBarLayout.place(subject: CGRect(x: 400, y: 100, width: 150, height: 100), label: label, bar: bar,
                                      visible: visible)
        #expect(p.bar.maxX == CGFloat(588), "\(p.bar.maxX - 588)")
        #expect(p.label.minX == p.bar.minX)          // still left-aligned with each other
    }

    @Test func alwaysInsideWithItsMargin() {
        let visible = CGRect(x: 0, y: 0, width: 522, height: 480)
        let subjects = [
            CGRect(x: -300, y: -400, width: 100, height: 100),   // scrolled out at the top left
            CGRect(x: 900, y: 900, width: 100, height: 100),     // out at the bottom right
            CGRect(x: 10, y: 10, width: 500, height: 460),       // as large as the canvas
            CGRect(x: 200, y: 460, width: 50, height: 10),       // at the bottom edge
        ]
        for s in subjects {
            let p = CutoutBarLayout.place(subject: s, label: label, bar: bar, visible: visible)
            let inner = visible.insetBy(dx: 12, dy: 12)
            #expect(inner.contains(p.bar), "bar \(p.bar) for \(s)")
            #expect(inner.contains(p.label), "label \(p.label) for \(s)")
            #expect(!p.label.intersects(p.bar))
        }
    }
}
