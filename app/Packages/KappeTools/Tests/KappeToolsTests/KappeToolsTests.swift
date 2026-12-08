// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeTools
import Testing

/// An sRGB image whose pixel (x, y) has red x*10, green y*10, blue 200.
private func ramp(width: Int, height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            bytes[i] = UInt8(x * 10); bytes[i + 1] = UInt8(y * 10); bytes[i + 2] = 200
        }
    }
    let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

@Suite struct SamplingTests {
    @Test func pointsToPixelsAt1xAnd2x() {
        let one = CGSize(width: 100, height: 50)
        #expect(PixelSampler.pixel(at: CGPoint(x: 10.7, y: 3.2), displaySize: one, imageSize: one) == PixelPoint(x: 10, y: 3))
        let two = CGSize(width: 200, height: 100)
        #expect(PixelSampler.pixel(at: CGPoint(x: 10.7, y: 3.2), displaySize: one, imageSize: two) == PixelPoint(x: 21, y: 6))
        #expect(PixelSampler.pixel(at: CGPoint(x: 10, y: 3), displaySize: one, imageSize: two) == PixelPoint(x: 20, y: 6))
        // Edges clamp into the image.
        #expect(PixelSampler.pixel(at: CGPoint(x: 100, y: 50), displaySize: one, imageSize: two) == PixelPoint(x: 199, y: 99))
        #expect(PixelSampler.pixel(at: CGPoint(x: -3, y: -1), displaySize: one, imageSize: two) == PixelPoint(x: 0, y: 0))
        #expect(PixelSampler.point(of: PixelPoint(x: 21, y: 6), displaySize: one, imageSize: two) == CGPoint(x: 10.5, y: 3))
    }

    @Test func readsTheRightPixelsAt2x() throws {
        let image = ramp(width: 8, height: 6)   // a 4 × 3 pt display at 2x
        let p = try #require(PixelSampler.pixel(at: CGPoint(x: 1.6, y: 2.4), displaySize: CGSize(width: 4, height: 3),
                                                imageSize: CGSize(width: 8, height: 6)))
        #expect(p == PixelPoint(x: 3, y: 4))
        #expect(PixelSampler.colour(of: image, at: p) == RGBColour(red: 30, green: 40, blue: 200))
        let grid = PixelSampler.grid(of: image, center: p, count: 3)
        #expect(grid[0] == RGBColour(red: 20, green: 30, blue: 200))   // top left: (2, 3)
        #expect(grid[4] == RGBColour(red: 30, green: 40, blue: 200))   // centre
        #expect(grid[8] == RGBColour(red: 40, green: 50, blue: 200))   // bottom right: (4, 5)
    }

    @Test func cellsOutsideTheImageAreEmpty() {
        let image = ramp(width: 4, height: 4)
        let grid = PixelSampler.grid(of: image, center: PixelPoint(x: 0, y: 3), count: 3)
        #expect(grid[0] == nil && grid[3] == nil && grid[6] == nil)             // left column: x = -1
        #expect(grid[6...8].allSatisfy { $0 == nil })                           // bottom row: y = 4
        #expect(grid[1] == RGBColour(red: 0, green: 20, blue: 200))
        #expect(grid[5] == RGBColour(red: 10, green: 30, blue: 200))
        #expect(PixelSampler.gridRect(center: PixelPoint(x: 5, y: 5), count: 9) == CGRect(x: 1, y: 1, width: 9, height: 9))
    }

    @Test func frameSamplerMatchesCropping() {
        let image = ramp(width: 9, height: 7)
        let sampler = FrameSampler(image: image)
        for center in [PixelPoint(x: 4, y: 3), PixelPoint(x: 0, y: 0), PixelPoint(x: 8, y: 6), PixelPoint(x: 1, y: 5)] {
            #expect(sampler.grid(center: center, count: 5) == PixelSampler.grid(of: image, center: center, count: 5))
        }
        #expect(sampler.subimage(CGRect(x: 2, y: 1, width: 3, height: 2))?.width == 3)
        #expect(sampler.colour(at: PixelPoint(x: 8, y: 6)) == RGBColour(red: 80, green: 60, blue: 200))
        #expect(sampler.grid(center: PixelPoint(x: 40, y: 40), count: 3).allSatisfy { $0 == nil })
    }

    @Test func convertsTheDisplaySpaceToSRGB() throws {
        // A Display P3 frame: its pixels come out as the same colour in sRGB.
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let wanted = CGColor(colorSpace: srgb, components: [123.0 / 255, 97.0 / 255, 1, 1])!
        let inP3 = try #require(wanted.converted(to: p3, intent: .relativeColorimetric, options: nil)?.components)
        var bytes: [UInt8] = [UInt8((inP3[0] * 255).rounded()), UInt8((inP3[1] * 255).rounded()), UInt8((inP3[2] * 255).rounded()), 255]
        let ctx = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: p3,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let picked = try #require(PixelSampler.colour(of: ctx.makeImage()!, at: PixelPoint(x: 0, y: 0)))
        #expect(bytes[2] < 255)   // the P3 value differs from the sRGB one
        #expect(abs(Int(picked.red) - 123) <= 1 && abs(Int(picked.green) - 97) <= 1 && picked.blue >= 254)
    }
}

@Suite struct ColourFormatTests {
    @Test func formatsOfTheDesign() {
        let c = RGBColour(red: 123, green: 97, blue: 255)
        #expect(c.hex == "#7B61FF")
        #expect(c.rgb == "123, 97, 255")
        #expect(c.hsl == "250, 100%, 69%")
        #expect(c.swiftUI == ".init(red: 0.48, green: 0.38, blue: 1)")
        #expect(c.formatted(.hsl) == c.hsl)
    }

    @Test func moreConversions() {
        #expect(RGBColour(red: 0, green: 0, blue: 0).hsl == "0, 0%, 0%")
        #expect(RGBColour(red: 255, green: 255, blue: 255).hsl == "0, 0%, 100%")
        #expect(RGBColour(red: 255, green: 0, blue: 0).hsl == "0, 100%, 50%")
        #expect(RGBColour(red: 13, green: 153, blue: 255).hsl == "205, 100%, 53%")
        #expect(RGBColour(red: 255, green: 0, blue: 128).hsl == "330, 100%, 50%")
        #expect(RGBColour(red: 128, green: 128, blue: 128).hsl == "0, 0%, 50%")
        #expect(RGBColour(red: 13, green: 153, blue: 255).hex == "#0D99FF")
        #expect(RGBColour(red: 0, green: 128, blue: 255).swiftUI == ".init(red: 0, green: 0.5, blue: 1)")
        #expect(RGBColour(red: 26, green: 3, blue: 250).swiftUI == ".init(red: 0.1, green: 0.01, blue: 0.98)")
        #expect(RGBColour(hex: "#7B61FF") == RGBColour(red: 123, green: 97, blue: 255))
        #expect(RGBColour(hex: "0d99ff")?.hex == "#0D99FF")
        #expect(RGBColour(hex: "#FA0")?.hex == "#FFAA00")
        #expect(RGBColour(hex: "#12345") == nil && RGBColour(hex: "zzzzzz") == nil)
    }

    @Test func formatOrderAndHistory() {
        #expect(ColourFormat.allCases.map(\.title) == ["HEX", "RGB", "HSL", "SwiftUI"])
        #expect(ColourFormat.swiftUI.next == .hex && ColourFormat.hex.next == .rgb)
        let a = RGBColour(red: 1, green: 2, blue: 3), b = RGBColour(red: 4, green: 5, blue: 6)
        #expect(ColourHistory.adding(a, to: [b, a]) == [a, b])
        let many = (0..<8).map { RGBColour(red: UInt8($0), green: 0, blue: 0) }
        let added = ColourHistory.adding(b, to: many)
        #expect(added.count == 8 && added.first == b && added.last == many[6])
    }
}

@Suite struct MagnifierPlacementTests {
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func colourLoupeAndPanel() {
        let panel = CGSize(width: 300, height: 200)
        let (loupe, frame) = MagnifierLayout.colourFrames(cursor: CGPoint(x: 432, y: 264), panelSize: panel, bounds: bounds)
        #expect(loupe == CGRect(x: 350, y: 182, width: 164, height: 164))   // Tool-colour.png
        #expect(frame.origin == CGPoint(x: 530, y: 182))
        let right = MagnifierLayout.colourFrames(cursor: CGPoint(x: 1300, y: 850), panelSize: panel, bounds: bounds)
        #expect(right.panel.origin == CGPoint(x: 1300 - 82 - 16 - 300, y: 700))
        #expect(MagnifierLayout.colour.cellSize > 13.62 && MagnifierLayout.colour.cellSize < 13.64)
        #expect(MagnifierLayout.colour.outerSize == 164)
    }
}

@Suite struct PinOpacityTests {
    @Test func stepsByTenPercentWithinTheRange() {
        #expect(PinGeometry.opacity(1, steppedBy: -0.1) == 0.9)
        #expect(PinGeometry.opacity(0.9, steppedBy: 0.1) == 1)
        #expect(PinGeometry.opacity(1, steppedBy: 0.1) == 1)
        #expect(PinGeometry.opacity(0.15, steppedBy: -0.1) == 0.1)
        #expect(PinGeometry.opacity(0.1, steppedBy: -0.1) == 0.1)
        #expect(PinGeometry.opacity(0.72, steppedBy: 0.1) == 0.82)
        var value = 1.0
        for _ in 0..<9 { value = PinGeometry.opacity(value, steppedBy: -0.1) }
        #expect(value == 0.1)
    }
}
