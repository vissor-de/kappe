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

/// The subject's mask over the original (schema 4 stored it as `cutout`, schema 5 inside `SubjectLift`). Nothing
/// of the original is changed; the renderer draws the subject through it.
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

/// The colours of the lifted subject's Colour background (Cutout-colour-light.png), in order after None.
public enum LiftColour: String, Codable, Sendable, CaseIterable {
    case white, sand, blush, ink

    public var hex: UInt32 {
        switch self {
        case .white: 0xFFFFFF
        case .sand: 0xEADBC8
        case .blush: 0xF2C1DD
        case .ink: 0x1C1C1E
        }
    }

    public var name: String {
        switch self {
        case .white: "White"
        case .sand: "Sand"
        case .blush: "Blush"
        case .ink: "Ink"
        }
    }
}

/// What shows behind a lifted subject, where the screenshot was.
public enum LiftBackground: Equatable, Sendable, Codable {
    /// The screenshot as it is (with its blur and pixelate objects).
    case original
    /// The same, blurred: `amount` 0…100, where 100 is a 40 point Gaussian blur.
    case blur(amount: Double)
    /// A solid colour; nil is None (transparent).
    case colour(LiftColour?)

    public static let amountRange: ClosedRange<Double> = 0...100
    /// The blur (Gaussian sigma) at amount 100, in image points.
    public static let maxBlur: Double = 40

    /// The subject can only leave its place when nothing of the screenshot shows behind it: Kappe cannot
    /// fill the hole it would leave.
    public var allowsMoving: Bool {
        if case .colour = self { return true }
        return false
    }

    /// The same background with its amount kept in range.
    public var clamped: LiftBackground {
        if case .blur(let amount) = self { return .blur(amount: min(max(amount, Self.amountRange.lowerBound), Self.amountRange.upperBound)) }
        return self
    }

    /// The blur in image points (0 for the others).
    public var blurPoints: Double {
        if case .blur(let amount) = self { return clampedAmount(amount) / 100 * Self.maxBlur }
        return 0
    }

    private func clampedAmount(_ a: Double) -> Double { min(max(a, Self.amountRange.lowerBound), Self.amountRange.upperBound) }

    // JSON: {"kind":"original"}, {"kind":"blur","amount":60}, {"kind":"colour","colour":"sand"} (no colour: None).
    private enum CodingKeys: String, CodingKey { case kind, amount, colour }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "original": self = .original
        case "blur": self = LiftBackground.blur(amount: try c.decode(Double.self, forKey: .amount)).clamped
        case "colour": self = .colour(try c.decodeIfPresent(LiftColour.self, forKey: .colour))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown lift background \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .original:
            try c.encode("original", forKey: .kind)
        case .blur(let amount):
            try c.encode("blur", forKey: .kind)
            try c.encode(amount, forKey: .amount)
        case .colour(let colour):
            try c.encode("colour", forKey: .kind)
            try c.encodeIfPresent(colour, forKey: .colour)
        }
    }
}

/// Lift to layer (schema 5): the subject under `mask` drawn as its own layer above the screenshot, with
/// `background` where it was. Nothing of the original is changed.
public struct SubjectLift: Codable, Equatable, Sendable {
    public static let scaleRange: ClosedRange<Double> = 0.1...8

    /// The subject at the original's size.
    public var mask: CutoutMask
    /// How far the subject moved, in image points. Used only with a Colour background.
    public var offset: CGPoint
    /// Uniform, around the centre of the mask's bounds. Used only with a Colour background.
    public var scale: Double {
        didSet { scale = Self.clampScale(scale) }
    }
    public var background: LiftBackground {
        didSet { background = background.clamped }
    }
    /// How many annotations, from the bottom of the document's `annotations`, are drawn behind the subject.
    /// The document keeps it within its annotation count (see `EditDocument.behindCount`).
    public var behindCount: Int {
        didSet { behindCount = max(0, behindCount) }
    }
    /// Hidden with the Layers panel's eye: not drawn, exported or hit. Missing in the JSON: false.
    public var subjectHidden: Bool
    public var backgroundHidden: Bool

    public init(mask: CutoutMask, offset: CGPoint = .zero, scale: Double = 1, background: LiftBackground = .colour(nil),
                behindCount: Int = 0, subjectHidden: Bool = false, backgroundHidden: Bool = false) {
        self.mask = mask
        self.offset = offset
        self.scale = Self.clampScale(scale)
        self.background = background.clamped
        self.behindCount = max(0, behindCount)
        self.subjectHidden = subjectHidden
        self.backgroundHidden = backgroundHidden
    }

    static func clampScale(_ s: Double) -> Double {
        guard s.isFinite else { return 1 }
        return min(max(s, scaleRange.lowerBound), scaleRange.upperBound)
    }

    private enum CodingKeys: String, CodingKey { case mask, offset, scale, background, behindCount, subjectHidden, backgroundHidden }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mask: try c.decode(CutoutMask.self, forKey: .mask),
                  offset: try c.decodeIfPresent(CGPoint.self, forKey: .offset) ?? .zero,
                  scale: try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1,
                  background: try c.decodeIfPresent(LiftBackground.self, forKey: .background) ?? .colour(nil),
                  behindCount: try c.decodeIfPresent(Int.self, forKey: .behindCount) ?? 0,
                  subjectHidden: try c.decodeIfPresent(Bool.self, forKey: .subjectHidden) ?? false,
                  backgroundHidden: try c.decodeIfPresent(Bool.self, forKey: .backgroundHidden) ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mask, forKey: .mask)
        try c.encode(offset, forKey: .offset)
        try c.encode(scale, forKey: .scale)
        try c.encode(background, forKey: .background)
        try c.encode(behindCount, forKey: .behindCount)
        if subjectHidden { try c.encode(true, forKey: .subjectHidden) }
        if backgroundHidden { try c.encode(true, forKey: .backgroundHidden) }
    }

    /// Whether `point` (image points) is on the subject where it is drawn: inside its mask, at its placed
    /// position. A hidden subject is never hit.
    public func contains(_ point: CGPoint, scale pixelsPerPoint: Double) -> Bool {
        guard !subjectHidden else { return false }
        let local = point.applying(placement(scale: pixelsPerPoint).inverted())
        let s = pixelsPerPoint > 0 ? pixelsPerPoint : 1
        let px = Int((Double(local.x) * s).rounded(.down)) - mask.bounds.x
        let py = Int((Double(local.y) * s).rounded(.down)) - mask.bounds.y
        guard px >= 0, py >= 0, px < mask.bounds.width, py < mask.bounds.height, let alpha = mask.alphaMask,
              alpha.width == mask.bounds.width, alpha.height == mask.bounds.height else { return false }
        return alpha[px, py] >= AlphaMask.threshold
    }

    /// The subject's size where it is drawn, in pixels (its bounds, times its scale with a Colour background).
    public var placedPixelSize: (width: Int, height: Int) {
        let s = background.allowsMoving ? scale : 1
        return (Int((Double(mask.bounds.width) * s).rounded()), Int((Double(mask.bounds.height) * s).rounded()))
    }

    /// The mask's bounds in image points.
    public func bounds(scale pixelsPerPoint: Double) -> CGRect {
        let s = pixelsPerPoint > 0 ? CGFloat(pixelsPerPoint) : 1
        let b = mask.bounds
        return CGRect(x: CGFloat(b.x) / s, y: CGFloat(b.y) / s, width: CGFloat(b.width) / s, height: CGFloat(b.height) / s)
    }

    /// Where the subject is drawn, as a transform of image points: moved by `offset` and scaled around the
    /// centre of its bounds. Identity with Original and Blur, which keep it in place (the stored values stay).
    public func placement(scale pixelsPerPoint: Double) -> CGAffineTransform {
        guard background.allowsMoving else { return .identity }
        let c = CGPoint(x: bounds(scale: pixelsPerPoint).midX, y: bounds(scale: pixelsPerPoint).midY)
        let s = CGFloat(scale)
        return CGAffineTransform(translationX: c.x + offset.x, y: c.y + offset.y).scaledBy(x: s, y: s).translatedBy(x: -c.x, y: -c.y)
    }

    /// The subject's bounds where it is drawn, in image points.
    public func placedBounds(scale pixelsPerPoint: Double) -> CGRect {
        bounds(scale: pixelsPerPoint).applying(placement(scale: pixelsPerPoint))
    }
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
