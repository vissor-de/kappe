// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeTools
import Testing

@Suite struct PinGeometryTests {
    @Test func smallCapturesOpenAtTheirRealSize() {
        #expect(PinGeometry.fit(CGSize(width: 480, height: 300), in: CGSize(width: 1440, height: 875)) == CGSize(width: 480, height: 300))
    }

    @Test func largeCapturesFitEightyPercentOfTheScreen() {
        // 3000 × 1000 on 1440 × 900: width limits, 1152 wide.
        let wide = PinGeometry.fit(CGSize(width: 3000, height: 1000), in: CGSize(width: 1440, height: 900))
        #expect(wide == CGSize(width: 1152, height: 384))
        // 1000 × 2000: height limits, 720 high.
        let tall = PinGeometry.fit(CGSize(width: 1000, height: 2000), in: CGSize(width: 1440, height: 900))
        #expect(tall == CGSize(width: 360, height: 720))
    }

    @Test func initialFrameIsCentredAndCascades() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let first = PinGeometry.initialFrame(natural: CGSize(width: 400, height: 200), visible: visible)
        #expect(first == CGRect(x: 520, y: 350, width: 400, height: 200))
        let second = PinGeometry.initialFrame(natural: CGSize(width: 400, height: 200), visible: visible, cascade: 1)
        #expect(second == CGRect(x: 544, y: 326, width: 400, height: 200))
    }

    @Test func cornerResizeKeepsTheAspectRatioAndTheOppositeCorner() {
        let natural = CGSize(width: 400, height: 200)
        let frame = CGRect(x: 100, y: 100, width: 400, height: 200)
        // Bottom right dragged right and a little down: width wins.
        let r = PinGeometry.resize(frame, corner: .bottomRight, to: CGPoint(x: 700, y: 90), natural: natural)
        #expect(r == CGRect(x: 100, y: 0, width: 600, height: 300))
        #expect(r.maxY == frame.maxY && r.minX == frame.minX)
        // Top left dragged inwards: smaller, bottom right fixed.
        let s = PinGeometry.resize(frame, corner: .topLeft, to: CGPoint(x: 300, y: 190), natural: natural)
        #expect(s == CGRect(x: 300, y: 100, width: 200, height: 100))
        // Height wins when the pointer went further vertically.
        let t = PinGeometry.resize(frame, corner: .topRight, to: CGPoint(x: 500, y: 500), natural: natural)
        #expect(t == CGRect(x: 100, y: 100, width: 800, height: 400))
        #expect(abs(t.width / t.height - 2) < 0.0001)
    }

    @Test func resizeStopsAtTheMinimum() {
        let natural = CGSize(width: 400, height: 200)
        let frame = CGRect(x: 0, y: 0, width: 400, height: 200)
        let r = PinGeometry.resize(frame, corner: .bottomRight, to: CGPoint(x: 1, y: 199), natural: natural)
        #expect(r.height == PinGeometry.minimumSide)
        #expect(r.width == 64)
    }

    @Test func zoomKeepsThePointUnderThePointer() {
        let natural = CGSize(width: 400, height: 200)
        let frame = CGRect(x: 100, y: 100, width: 400, height: 200)
        let anchor = CGPoint(x: 200, y: 150)   // a quarter in, a quarter up
        let z = PinGeometry.zoomed(frame, natural: natural, by: 2, around: anchor)
        #expect(z == CGRect(x: 0, y: 50, width: 800, height: 400))
        #expect(PinGeometry.zoom(of: z, natural: natural) == 2)
        let huge = PinGeometry.zoomed(z, natural: natural, by: 100, around: anchor)
        #expect(PinGeometry.zoom(of: huge, natural: natural) == PinGeometry.maximumZoom)
    }

    @Test func doubleClickReturnsToOneHundredPercentAroundTheCentre() {
        let natural = CGSize(width: 1600, height: 1000)
        let fitted = CGRect(x: 100, y: 100, width: 800, height: 500)
        let actual = PinGeometry.actualSize(fitted, natural: natural)
        #expect(actual.size == natural)
        #expect(actual.midX == fitted.midX && actual.midY == fitted.midY)
    }

    @Test func cornersAreFoundNearTheEdges() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 200)
        #expect(PinGeometry.corner(at: CGPoint(x: 3, y: 197), in: frame) == .topLeft)
        #expect(PinGeometry.corner(at: CGPoint(x: 398, y: 2), in: frame) == .bottomRight)
        #expect(PinGeometry.corner(at: CGPoint(x: 200, y: 100), in: frame) == nil)
        #expect(PinGeometry.corner(at: CGPoint(x: 200, y: 2), in: frame) == nil)
    }

    @Test func barSitsBelowRightAlignedOrAboveAtTheBottom() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let bar = CGSize(width: 300, height: 42)
        let below = PinGeometry.barOrigin(image: CGRect(x: 600, y: 400, width: 480, height: 300), bar: bar, visible: visible)
        #expect(below == CGPoint(x: 780, y: 350))
        let above = PinGeometry.barOrigin(image: CGRect(x: 600, y: 20, width: 480, height: 300), bar: bar, visible: visible)
        #expect(above == CGPoint(x: 780, y: 328))
    }
}

@Suite struct TextGrabTests {
    /// A 4 × 3 image whose pixel (x, y) has red = x * 10 + y (top-left origin).
    private func numbered(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                bytes[i] = UInt8(x * 10 + y); bytes[i + 1] = 0; bytes[i + 2] = 0
            }
        }
        let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    private func red(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let data = image.dataProvider!.data! as Data
        return data[y * image.bytesPerRow + x * 4]
    }

    @Test func cropAtOneX() throws {
        let image = numbered(width: 20, height: 10)
        let crop = try #require(TextGrab.crop(image, selection: CGRect(x: 3, y: 2, width: 5, height: 4),
                                              displaySize: CGSize(width: 20, height: 10)))
        #expect(crop.width == 5 && crop.height == 4)
        #expect(red(crop, x: 0, y: 0) == 32)
    }

    @Test func cropAtTwoX() throws {
        let image = numbered(width: 20, height: 12)   // a 10 × 6 pt display at 2x
        let crop = try #require(TextGrab.crop(image, selection: CGRect(x: 1.5, y: 1, width: 3, height: 2.5),
                                              displaySize: CGSize(width: 10, height: 6)))
        #expect(crop.width == 6 && crop.height == 5)
        #expect(red(crop, x: 0, y: 0) == 32)   // pixel (3, 2)
        #expect(TextGrab.pixelRect(for: CGRect(x: 8, y: 4, width: 10, height: 10), displaySize: CGSize(width: 10, height: 6),
                                   imageSize: CGSize(width: 20, height: 12)) == CGRect(x: 16, y: 8, width: 4, height: 4))
        #expect(TextGrab.pixelRect(for: CGRect(x: 4, y: 2, width: 0, height: 3), displaySize: CGSize(width: 10, height: 6),
                                   imageSize: CGSize(width: 20, height: 12)) == nil)
    }

    @Test func copiedTextKeepsOrJoinsLines() {
        let lines = ["Something went wrong", "  We could not load your invoices.", "", "Error 500"]
        #expect(TextGrab.withLineBreaks(lines) == "Something went wrong\nWe could not load your invoices.\nError 500")
        #expect(TextGrab.oneLine(lines) == "Something went wrong We could not load your invoices. Error 500")
        #expect(TextGrab.title(lineCount: 4) == "4 lines copied")
        #expect(TextGrab.title(lineCount: 1) == "1 line copied")
    }

    @Test func highlightsAreFlippedAndPadded() {
        let boxes = [CGRect(x: 0.1, y: 0.75, width: 0.5, height: 0.2)]
        let rects = TextGrab.highlights(boxes, selectionSize: CGSize(width: 200, height: 100))
        #expect(rects == [CGRect(x: 16, y: 1, width: 108, height: 28)])
    }
}
