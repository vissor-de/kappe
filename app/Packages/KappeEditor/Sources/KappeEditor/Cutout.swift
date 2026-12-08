// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An 8-bit coverage mask, one value per pixel, rows top to bottom: 255 keeps a pixel, 0 removes it, the
/// values between are the soft edge. Cut out builds one from Vision's instance masks; the maths here
/// (bounds, crop, alpha) has no Vision in it, so it is tested with synthetic masks.
public struct AlphaMask: Equatable, Sendable {
    /// A pixel counts as part of the subject from this value up (about 3 %), so the faint fringe of a soft
    /// mask does not widen the crop.
    public static let threshold: UInt8 = 8

    public let width: Int
    public let height: Int
    public var values: [UInt8]

    public init(width: Int, height: Int, values: [UInt8]) {
        precondition(values.count == width * height, "AlphaMask: \(values.count) values for \(width) × \(height)")
        self.width = width
        self.height = height
        self.values = values
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height, values: [UInt8](repeating: fill, count: width * height))
    }

    public subscript(x: Int, y: Int) -> UInt8 {
        get { values[y * width + x] }
        set { values[y * width + x] = newValue }
    }

    /// The smallest rectangle holding every pixel at or above `threshold`; nil when there is none.
    public func bounds(threshold: UInt8 = Self.threshold) -> PixelRect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where values[row + x] >= threshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else { return nil }
        return PixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// The part under `rect`, which may reach outside the mask (padding): outside counts as 0.
    public func cropped(to rect: PixelRect) -> AlphaMask {
        var out = AlphaMask(width: max(0, rect.width), height: max(0, rect.height))
        for y in 0..<out.height {
            let sy = rect.y + y
            guard sy >= 0, sy < height else { continue }
            for x in 0..<out.width {
                let sx = rect.x + x
                guard sx >= 0, sx < width else { continue }
                out.values[y * out.width + x] = values[sy * width + sx]
            }
        }
        return out
    }

    /// The larger of the two values per pixel (several instances selected). Same size only.
    public func union(_ other: AlphaMask) -> AlphaMask {
        precondition(width == other.width && height == other.height)
        return AlphaMask(width: width, height: height, values: zip(values, other.values).map { max($0, $1) })
    }

    /// A gray image of the mask (no alpha channel), usable with CGContext.clip(to:mask:).
    public var cgImage: CGImage? {
        guard width > 0, height > 0, let provider = CGDataProvider(data: Data(values) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Reads any image as a mask: its gray value.
    public init?(image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, values: bytes)
    }

    /// Lossless 8-bit gray PNG, for the edit JSON.
    public func pngData() -> Data? {
        guard let image = cgImage else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    public init?(pngData: Data) {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image: image)
    }
}

/// Remove background, stored in the edit JSON (schema 4): the subject's mask over the original. Nothing
/// of the original is changed; the renderer draws the image (and its blur and pixelate areas) through it.
public struct CutoutMask: Codable, Equatable, Sendable {
    /// Where the mask sits, in the original's pixels.
    public var bounds: PixelRect
    /// `bounds.width` × `bounds.height` gray PNG (see AlphaMask), base64 in the JSON.
    public var mask: Data

    public init(bounds: PixelRect, mask: Data) {
        self.bounds = bounds
        self.mask = mask
    }

    /// From a mask the size of the original: kept only within the subject's bounds. nil: no subject.
    public init?(fullMask: AlphaMask) {
        guard let bounds = fullMask.bounds(), let png = fullMask.cropped(to: bounds).pngData() else { return nil }
        self.init(bounds: bounds, mask: png)
    }

    public var alphaMask: AlphaMask? { AlphaMask(pngData: mask) }
}

/// The cut-out image: Copy cut-out and Save as capture.
public enum CutoutMath {
    /// "Keep edge padding": this many points around the subject.
    public static let edgePadding = 16

    /// The rectangle the output covers: the subject's bounds grown by `padding` pixels on every side.
    /// Opaque output (no transparent background) stays inside the image, which has nothing beyond its edge.
    public static func outputRect(bounds: PixelRect, padding: Int, image: PixelRect, transparent: Bool) -> PixelRect {
        let grown = PixelRect(x: bounds.x - padding, y: bounds.y - padding,
                              width: bounds.width + 2 * padding, height: bounds.height + 2 * padding)
        guard !transparent else { return grown }
        let x0 = max(grown.x, image.x), y0 = max(grown.y, image.y)
        let x1 = min(grown.x + grown.width, image.x + image.width), y1 = min(grown.y + grown.height, image.y + image.height)
        return PixelRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    /// The subject of `original` under `mask` (the original's size): cropped to its bounds (plus padding),
    /// with the mask as alpha when `transparent`, else the plain pixels of that rectangle. nil: no subject.
    public static func image(original: CGImage, mask: AlphaMask, transparent: Bool = true, padding: Int = 0) -> CGImage? {
        guard mask.width == original.width, mask.height == original.height, let bounds = mask.bounds() else { return nil }
        let full = PixelRect(x: 0, y: 0, width: original.width, height: original.height)
        let rect = outputRect(bounds: bounds, padding: max(0, padding), image: full, transparent: transparent)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let space = original.colorSpace?.model == .rgb ? original.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: rect.width, height: rect.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Core Graphics is y-up: the original's top row lands at the output's top.
        let place = CGRect(x: -rect.x, y: rect.y + rect.height - original.height, width: original.width, height: original.height)
        if transparent {
            guard let clip = mask.cropped(to: rect).cgImage else { return nil }
            ctx.clip(to: CGRect(x: 0, y: 0, width: rect.width, height: rect.height), mask: clip)
        }
        ctx.interpolationQuality = .none
        ctx.draw(original, in: place)
        return ctx.makeImage()
    }
}
