// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeTools
import Testing

/// A white image with a filled rectangle of `colour` (pixel coordinates, top-left origin).
private func canvas(width: Int, height: Int, box: CGRect, colour: (UInt8, UInt8, UInt8), noise: UInt8 = 0) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            if box.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                bytes[i] = colour.0; bytes[i + 1] = colour.1; bytes[i + 2] = colour.2
            } else if noise > 0, (x + y) % 2 == 0 {
                bytes[i] = 255 - noise; bytes[i + 1] = 255 - noise; bytes[i + 2] = 255 - noise
            }
        }
    }
    let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

@Suite struct SnapLevelTests {
    let window = CGRect(x: 100, y: 100, width: 800, height: 600)

    @Test func stacksSmallestToLargestWithoutDuplicates() {
        let chain = [
            ElementLevel(frame: CGRect(x: 200, y: 200, width: 80, height: 24), label: "Continue"),
            ElementLevel(frame: CGRect(x: 200, y: 200, width: 80, height: 24), label: "Group"),          // same as child
            ElementLevel(frame: CGRect(x: 150, y: 150, width: 0, height: 300), label: "Empty"),          // zero width
            ElementLevel(frame: CGRect(x: 180, y: 180, width: 400, height: 300), label: "Frame"),
            ElementLevel(frame: CGRect(x: 50, y: 120, width: 2000, height: 40), label: "Too wide"),      // outside the window
            ElementLevel(frame: window, label: "Checkout"),
        ]
        let levels = SnapLevels.stack(chain, window: window)
        #expect(levels.map(\.label) == ["Continue", "Frame", "Checkout"])
        #expect(levels.first?.frame == CGRect(x: 200, y: 200, width: 80, height: 24))
    }

    @Test func noLevelsAndLabels() {
        #expect(SnapLevels.stack([], window: window).isEmpty)
        #expect(SnapLevels.stack([ElementLevel(frame: .zero, label: "x")], window: nil).isEmpty)
        #expect(SnapLevels.move(0, by: 1, count: 0) == 0)
        #expect(SnapLevels.move(0, by: -1, count: 3) == 0)
        #expect(SnapLevels.move(1, by: 1, count: 3) == 2 && SnapLevels.move(2, by: 1, count: 3) == 2)
        #expect(SnapLevels.label(title: "  Pay now ", roleDescription: "button", role: "AXButton") == "Pay now")
        #expect(SnapLevels.label(title: "", roleDescription: "group", role: "AXGroup") == "Group")
        #expect(SnapLevels.label(title: nil, roleDescription: nil, role: "AXScrollArea") == "ScrollArea")
        #expect(SnapLevels.label(title: nil, roleDescription: nil, role: nil) == "Element")
        // No AX levels: snapping leaves points where they are.
        #expect(EdgeSnap.snap(CGPoint(x: 13, y: 7), to: []) == CGPoint(x: 13, y: 7))
    }

    @Test func edgesSnapWithin6pt() {
        #expect(EdgeSnap.snap(104, to: [100, 300]) == 100)
        #expect(EdgeSnap.snap(106, to: [100]) == 100)
        #expect(EdgeSnap.snap(106.5, to: [100]) == 106.5)
        #expect(EdgeSnap.snap(103, to: [100, 105]) == 105)   // the nearest wins
        let frames = [CGRect(x: 100, y: 50, width: 200, height: 100)]
        #expect(EdgeSnap.snap(CGPoint(x: 297, y: 156), to: frames) == CGPoint(x: 300, y: 150))
        #expect(EdgeSnap.snap(CGPoint(x: 200, y: 100), to: frames) == CGPoint(x: 200, y: 100))
    }
}

@Suite struct MeasureMathTests {
    @Test func distancesAt1xAnd2x() {
        let p = CGPoint(x: 10.7, y: 20.2)
        #expect(MeasureMath.onPixelGrid(p, scale: 1) == CGPoint(x: 10, y: 20))
        #expect(MeasureMath.onPixelGrid(p, scale: 2) == CGPoint(x: 10.5, y: 20))
        let at2x = MeasureGuide(start: MeasureMath.onPixelGrid(CGPoint(x: 10.2, y: 5), scale: 2),
                                end: MeasureMath.onPixelGrid(CGPoint(x: 22.9, y: 5), scale: 2))
        #expect(at2x.label == "12.5" && at2x.copyValue == "12.5 pt")
        let at1x = MeasureGuide(start: MeasureMath.onPixelGrid(CGPoint(x: 10.2, y: 5), scale: 1),
                                end: MeasureMath.onPixelGrid(CGPoint(x: 22.9, y: 5), scale: 1))
        #expect(at1x.label == "12" && at1x.copyValue == "12 pt")
        let slanted = MeasureGuide(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 240, y: 32))
        #expect(slanted.label == "240 × 32" && slanted.copyValue == "240 × 32")
        #expect(MeasureGuide(start: CGPoint(x: 5, y: 86), end: CGPoint(x: 5, y: 16)).label == "70")
        #expect(MeasureMath.size(CGSize(width: 324, height: 434)) == "324 × 434")
        #expect(MeasureMath.number(0.04) == "0" && MeasureMath.number(16) == "16")
    }

    @Test func shiftLocksAnAxis() {
        #expect(MeasureMath.axisLocked(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 100, y: 30)) == CGPoint(x: 100, y: 10))
        #expect(MeasureMath.axisLocked(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 20, y: 90)) == CGPoint(x: 10, y: 90))
    }

    @Test func spacingBetweenElements() {
        // Tool-measure.png: two 324 × 434 elements 43 pt apart.
        let a = CGRect(x: 401, y: 226, width: 324, height: 434), b = CGRect(x: 768, y: 226, width: 324, height: 434)
        let guides = MeasureMath.spacing(between: a, and: b)
        #expect(guides == [MeasureGuide(start: CGPoint(x: 725, y: 443), end: CGPoint(x: 768, y: 443))])
        #expect(guides[0].label == "43" && MeasureMath.copyValue(guides) == "43 pt")
        // Diagonal neighbours: a horizontal and a vertical gap.
        let c = CGRect(x: 800, y: 700, width: 50, height: 50)
        let both = MeasureMath.spacing(between: a, and: c)
        #expect(both.count == 2 && MeasureMath.copyValue(both) == "75 × 40")
        // One inside the other: the four inner distances.
        let inner = CGRect(x: 420, y: 250, width: 100, height: 100)
        #expect(MeasureMath.spacing(between: a, and: inner).map(\.label) == ["24", "205", "310", "19"])
        #expect(MeasureMath.spacing(between: a, and: a).isEmpty)
    }
}

@Suite struct EdgeDetectionTests {
    @Test func findsTheBoxAroundTheCursor() {
        // A 40 × 30 grey box at (20, 10) on white.
        let image = canvas(width: 100, height: 60, box: CGRect(x: 20, y: 10, width: 40, height: 30), colour: (120, 120, 120))
        let sampler = FrameSampler(image: image)
        let box = EdgeScanner.box(in: sampler, around: PixelPoint(x: 30, y: 20))
        #expect(box.minX == 20 && box.maxX == 60 && box.minY == 10 && box.maxY == 40)
        // Outside the box the white runs to the image edge on the left and top.
        let outside = EdgeScanner.box(in: sampler, around: PixelPoint(x: 5, y: 5))
        #expect(outside.minX == nil && outside.minY == nil && outside.maxX == nil && outside.maxY == nil)
        let right = EdgeScanner.box(in: sampler, around: PixelPoint(x: 80, y: 20))
        #expect(right.minX == 60 && right.maxX == nil)
    }

    @Test func toleranceIgnoresNoise() {
        let image = canvas(width: 50, height: 20, box: CGRect(x: 30, y: 0, width: 20, height: 20), colour: (0, 0, 0), noise: 10)
        let box = EdgeScanner.box(in: FrameSampler(image: image), around: PixelPoint(x: 10, y: 10))
        #expect(box.maxX == 30)
        #expect(EdgeScanner.firstChange(in: []) == nil)
        let row = [RGBColour(red: 10, green: 10, blue: 10), RGBColour(red: 26, green: 10, blue: 10), RGBColour(red: 27, green: 10, blue: 10)]
        #expect(EdgeScanner.firstChange(in: row) == 2)
        #expect(EdgeScanner.strip(from: PixelPoint(x: 3, y: 2), .up, imageSize: CGSize(width: 10, height: 10)) == CGRect(x: 3, y: 0, width: 1, height: 3))
        #expect(EdgeScanner.strip(from: PixelPoint(x: 3, y: 2), .right, imageSize: CGSize(width: 10, height: 10)) == CGRect(x: 3, y: 2, width: 7, height: 1))
    }

    @Test func worksAt2x() {
        // The same box on a 2x frame: pixel edges divide by 2 to give points.
        let image = canvas(width: 200, height: 120, box: CGRect(x: 40, y: 20, width: 80, height: 60), colour: (120, 120, 120))
        let sampler = FrameSampler(image: image)
        let cursor = PixelSampler.pixel(at: CGPoint(x: 30, y: 20), displaySize: CGSize(width: 100, height: 60), imageSize: sampler.size)!
        let box = EdgeScanner.box(in: sampler, around: cursor)
        #expect(box.minX.map { CGFloat($0) / 2 } == 20 && box.maxX.map { CGFloat($0) / 2 } == 60)
        #expect(box.minY.map { CGFloat($0) / 2 } == 10 && box.maxY.map { CGFloat($0) / 2 } == 40)
    }
}
