// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A pixel position in an image, origin top left.
public struct PixelPoint: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

/// Reads pixels of a frozen display frame. Only the few pixels asked for are drawn, never the whole frame.
public enum PixelSampler {
    /// The image pixel under a display-local point (top-left origin, points). At 2x a point covers
    /// 2 × 2 pixels and this is its top-left one; positions are clamped into the image.
    public static func pixel(at point: CGPoint, displaySize: CGSize, imageSize: CGSize) -> PixelPoint? {
        guard displaySize.width > 0, displaySize.height > 0, imageSize.width >= 1, imageSize.height >= 1 else { return nil }
        let sx = imageSize.width / displaySize.width, sy = imageSize.height / displaySize.height
        let x = Int((point.x * sx).rounded(.down)), y = Int((point.y * sy).rounded(.down))
        return PixelPoint(x: min(max(0, x), Int(imageSize.width) - 1), y: min(max(0, y), Int(imageSize.height) - 1))
    }

    /// The display-local point at the top-left corner of a pixel (for the coordinates readout and arrow keys).
    public static func point(of pixel: PixelPoint, displaySize: CGSize, imageSize: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(pixel.x) * displaySize.width / imageSize.width,
                y: CGFloat(pixel.y) * displaySize.height / imageSize.height)
    }

    /// The `count` × `count` pixels centred on `center` (count is odd).
    public static func gridRect(center: PixelPoint, count: Int) -> CGRect {
        let half = count / 2
        return CGRect(x: center.x - half, y: center.y - half, width: count, height: count)
    }

    /// The grid around `center` converted to sRGB, row by row from the top; nil for cells outside the image.
    /// The frame is in the display's colour space; drawing it into an sRGB bitmap converts it.
    public static func grid(of image: CGImage, center: PixelPoint, count: Int) -> [RGBColour?] {
        var cells = [RGBColour?](repeating: nil, count: count * count)
        let rect = gridRect(center: center, count: count)
        let visible = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !visible.isNull, visible.width >= 1, visible.height >= 1,
              let crop = image.cropping(to: visible),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return cells }
        var bytes = [UInt8](repeating: 0, count: count * count * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: count, height: count, bitsPerComponent: 8,
                                      bytesPerRow: count * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            // Bitmap row 0 is the top; CG's y axis points up.
            let dx = visible.minX - rect.minX, dy = visible.minY - rect.minY
            ctx.draw(crop, in: CGRect(x: dx, y: CGFloat(count) - dy - visible.height, width: visible.width, height: visible.height))
            return true
        }
        guard drawn else { return cells }
        for row in 0..<count {
            for col in 0..<count {
                let px = Int(rect.minX) + col, py = Int(rect.minY) + row
                guard px >= Int(visible.minX), px < Int(visible.maxX), py >= Int(visible.minY), py < Int(visible.maxY) else { continue }
                let i = (row * count + col) * 4
                let a = bytes[i + 3]
                func un(_ v: UInt8) -> UInt8 {   // screen frames are opaque; undo premultiplying otherwise
                    a == 255 || a == 0 ? v : UInt8(min(255, (Double(v) * 255 / Double(a)).rounded()))
                }
                cells[row * count + col] = RGBColour(red: un(bytes[i]), green: un(bytes[i + 1]), blue: un(bytes[i + 2]))
            }
        }
        return cells
    }

    /// Every pixel of `image` in sRGB, row by row from the top.
    public static func pixels(of image: CGImage) -> [RGBColour?] {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return [] }
        return (0..<(w * h)).map { RGBColour(red: bytes[$0 * 4], green: bytes[$0 * 4 + 1], blue: bytes[$0 * 4 + 2]) }
    }

    /// One pixel in sRGB.
    public static func colour(of image: CGImage, at pixel: PixelPoint) -> RGBColour? {
        grid(of: image, center: pixel, count: 1).first ?? nil
    }
}
