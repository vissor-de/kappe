// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The pure image part of Copy for AI (docs/02-architecture.md): long edge at most `maxEdge`, aspect ratio
/// kept, never upscaled, PNG. Shared by KappeAI's CopyForAI (app clipboard) and kappe-mcp (no AppKit).
public enum ImageDownscale {
    public static let defaultMaxEdge = 1568

    /// The size with the long edge at most `maxEdge`, aspect ratio kept, never larger than the input.
    public static func targetSize(width: Int, height: Int, maxEdge: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > maxEdge, maxEdge > 0, width > 0, height > 0 else { return (width, height) }
        let factor = Double(maxEdge) / Double(long)
        if width >= height {
            return (maxEdge, max(1, Int((Double(height) * factor).rounded())))
        }
        return (max(1, Int((Double(width) * factor).rounded())), maxEdge)
    }

    /// The image scaled down to `targetSize` with high-quality interpolation (the same image when it fits).
    public static func downscale(_ image: CGImage, maxEdge: Int) -> CGImage? {
        let size = targetSize(width: image.width, height: image.height, maxEdge: maxEdge)
        if size.width == image.width && size.height == image.height { return image }
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return ctx.makeImage()
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    public static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary)
    }

    /// kappe-mcp's limit for one image: MCP clients refuse larger ones (base64 adds a third on top).
    public static let mcpMaxBytes = 3_500_000
    /// The smallest long edge the size limit goes down to.
    public static let minimumEdge = 64

    /// A file downscaled and encoded as PNG, with its final size. With `maxBytes`, a PNG still larger than
    /// that (noise, photos) is scaled down further, from the original each time, until it fits.
    public static func png(of url: URL, maxEdge: Int, maxBytes: Int? = nil) -> (data: Data, width: Int, height: Int)? {
        guard let image = loadImage(url) else { return nil }
        return png(of: image, maxEdge: maxEdge, maxBytes: maxBytes)
    }

    public static func png(of image: CGImage, maxEdge: Int, maxBytes: Int? = nil) -> (data: Data, width: Int, height: Int)? {
        var edge = maxEdge
        while true {
            guard let scaled = downscale(image, maxEdge: edge), let data = pngData(scaled) else { return nil }
            let long = max(scaled.width, scaled.height)
            guard let maxBytes, data.count > maxBytes, long > minimumEdge else { return (data, scaled.width, scaled.height) }
            // PNG size grows with the pixel count: shrink the edge by the square root of the excess, at least 10 %.
            let factor = min(0.9, (Double(maxBytes) / Double(data.count)).squareRoot() * 0.95)
            edge = max(minimumEdge, Int(Double(long) * factor))
        }
    }
}
