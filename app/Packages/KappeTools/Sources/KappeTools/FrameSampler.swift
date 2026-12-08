// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// Samples one frozen frame for the colour picker's loupe. The frame's bytes are read once (on the first sample);
/// every mouse move then copies only the few pixels shown into a tiny image in the frame's own pixel
/// format and colour space, which PixelSampler converts to sRGB.
public final class FrameSampler: @unchecked Sendable {
    public let image: CGImage
    private let lock = NSLock()
    private var bytes: CFData?
    private var loaded = false

    public init(image: CGImage) { self.image = image }

    public var size: CGSize { CGSize(width: image.width, height: image.height) }

    /// Reads the frame's bytes now (a copy of the whole frame, tens of milliseconds for a 6K display), so
    /// the first loupe does not wait for it. Safe from any thread.
    public func preload() { _ = frameBytes() }

    public func grid(center: PixelPoint, count: Int) -> [RGBColour?] {
        let rect = PixelSampler.gridRect(center: center, count: count)
        let visible = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !visible.isNull, visible.width >= 1, visible.height >= 1 else {
            return [RGBColour?](repeating: nil, count: count * count)
        }
        guard let sub = subimage(visible) else { return PixelSampler.grid(of: image, center: center, count: count) }
        return PixelSampler.grid(of: sub, center: PixelPoint(x: center.x - Int(visible.minX), y: center.y - Int(visible.minY)),
                                 count: count)
    }

    /// The sRGB colours of `rect` (inside the image), row by row from the top.
    public func pixels(in rect: CGRect) -> [RGBColour] {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return [] }
        let source = subimage(r) ?? image.cropping(to: r)
        guard let source else { return [] }
        return PixelSampler.pixels(of: source).compactMap { $0 }
    }

    public func colour(at pixel: PixelPoint) -> RGBColour? {
        grid(center: pixel, count: 1).first ?? nil
    }

    /// The pixels of `rect` (inside the image) as their own small image, or nil when the frame's
    /// bytes can not be read directly (then the caller crops the frame instead).
    func subimage(_ rect: CGRect) -> CGImage? {
        let bitsPerPixel = image.bitsPerPixel
        guard bitsPerPixel % 8 == 0, let data = frameBytes() else { return nil }
        let bpp = bitsPerPixel / 8
        let x = Int(rect.minX), y = Int(rect.minY), w = Int(rect.width), h = Int(rect.height)
        let srcRow = image.bytesPerRow
        let length = CFDataGetLength(data)
        guard let base = CFDataGetBytePtr(data), (y + h - 1) * srcRow + (x + w) * bpp <= length else { return nil }
        var out = Data(count: w * h * bpp)
        out.withUnsafeMutableBytes { buffer in
            guard let dst = buffer.baseAddress else { return }
            for row in 0..<h {
                memcpy(dst + row * w * bpp, base + (y + row) * srcRow + x * bpp, w * bpp)
            }
        }
        guard let provider = CGDataProvider(data: out as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: bitsPerPixel,
                       bytesPerRow: w * bpp, space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    private func frameBytes() -> CFData? {
        lock.lock(); defer { lock.unlock() }
        if !loaded {
            loaded = true
            bytes = image.dataProvider?.data
        }
        return bytes
    }
}
