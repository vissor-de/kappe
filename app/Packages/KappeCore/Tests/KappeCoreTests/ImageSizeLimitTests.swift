// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Testing
@testable import KappeCore

@Suite struct ImageSizeLimitTests {
    /// Random pixels: a PNG that does not compress, about 4 bytes per pixel.
    private func noise(_ width: Int, _ height: Int) -> CGImage {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let value = generator.next()
            bytes[i] = UInt8(truncatingIfNeeded: value)
            bytes[i + 1] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[i + 2] = UInt8(truncatingIfNeeded: value >> 16)
        }
        let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return ctx.makeImage()!
    }

    @Test func largePNGsAreScaledDownUntilTheyFit() throws {
        let image = noise(1568, 1200)
        let plain = try #require(ImageDownscale.png(of: image, maxEdge: 1568))
        #expect(plain.data.count > ImageDownscale.mcpMaxBytes)   // the case kappe-mcp must not send
        let limited = try #require(ImageDownscale.png(of: image, maxEdge: 1568, maxBytes: ImageDownscale.mcpMaxBytes))
        #expect(limited.data.count <= ImageDownscale.mcpMaxBytes)
        #expect(limited.width < 1568 && limited.width > 800)   // only as much smaller as needed
        #expect(abs(Double(limited.width) / Double(limited.height) - 1568.0 / 1200) < 0.01)
    }

    @Test func smallPNGsAreLeftAsTheyAre() throws {
        let image = noise(400, 300)
        let limited = try #require(ImageDownscale.png(of: image, maxEdge: 1568, maxBytes: ImageDownscale.mcpMaxBytes))
        #expect(limited.width == 400 && limited.height == 300)
    }

    @Test func aTinyLimitStopsAtTheMinimumEdge() throws {
        let limited = try #require(ImageDownscale.png(of: noise(1000, 500), maxEdge: 1000, maxBytes: 10))
        #expect(max(limited.width, limited.height) == ImageDownscale.minimumEdge)
    }
}
