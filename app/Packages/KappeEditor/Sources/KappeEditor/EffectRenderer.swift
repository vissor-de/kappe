// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreImage
import Foundation

/// Blur (Gaussian) and pixelate (CIPixellate) of a rectangle of the original's pixels, with Core Image.
/// The editor canvas and the export both come through here, from EditRenderer.
enum EffectRenderer {
    /// No colour management: the pixels around the area are untouched, so the effect must not shift colours.
    static let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                                                 .cacheIntermediates: false])

    /// The effect for `pixels` (a rect of `image`, top-left origin), the same size as that rect.
    static func image(kind: Annotation.Kind, strength: EffectStrength, of image: CGImage, pixels: CGRect,
                      pixelsPerPoint: CGFloat) -> CGImage? {
        let key = EffectCache.Key(image: ObjectIdentifier(image), kind: kind, strength: strength, pixels: pixels)
        if let cached = EffectCache.shared.get(key) { return cached }
        let source = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
        // Core Image's origin is bottom left.
        let area = CGRect(x: pixels.minX, y: CGFloat(image.height) - pixels.maxY, width: pixels.width, height: pixels.height)
        let output: CIImage
        switch kind {
        case .blur:
            let radius = strength.blurRadius * pixelsPerPoint
            // Pixels next to the area feed the blur, as on screen; beyond the image the edge repeats.
            output = source.cropped(to: area.insetBy(dx: -3 * radius, dy: -3 * radius)).clampedToExtent()
                .applyingGaussianBlur(sigma: radius).cropped(to: area)
        case .pixelate:
            let filter = CIFilter(name: "CIPixellate")!
            filter.setValue(source.cropped(to: area).clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(max(1, strength.pixelSize * pixelsPerPoint), forKey: kCIInputScaleKey)
            // Cells start at the area's top-left corner.
            filter.setValue(CIVector(x: area.minX, y: area.maxY), forKey: kCIInputCenterKey)
            guard let result = filter.outputImage else { return nil }
            output = result.cropped(to: area)
        default:
            return nil
        }
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let cg = context.createCGImage(output, from: area, format: .RGBA8, colorSpace: space) else { return nil }
        EffectCache.shared.set(key, cg)
        return cg
    }
}

/// Recent effect images, so redrawing the canvas does not recompute them.
final class EffectCache: @unchecked Sendable {
    struct Key: Hashable {
        let image: ObjectIdentifier
        let kind: Annotation.Kind
        let strength: EffectStrength
        let x, y, w, h: Int

        init(image: ObjectIdentifier, kind: Annotation.Kind, strength: EffectStrength, pixels: CGRect) {
            self.image = image
            self.kind = kind
            self.strength = strength
            x = Int(pixels.minX); y = Int(pixels.minY); w = Int(pixels.width); h = Int(pixels.height)
        }
    }

    static let shared = EffectCache()
    static let limit = 48

    private let lock = NSLock()
    private var items: [Key: CGImage] = [:]
    private var order: [Key] = []

    func get(_ key: Key) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        return items[key]
    }

    func set(_ key: Key, _ image: CGImage) {
        lock.lock(); defer { lock.unlock() }
        if items.updateValue(image, forKey: key) == nil { order.append(key) }
        while order.count > Self.limit { items[order.removeFirst()] = nil }
    }
}
