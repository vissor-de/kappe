// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A rectangle in the original's pixels, origin top left. The crop fields show these numbers exactly.
public struct PixelRect: Codable, Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var center: CGPoint { CGPoint(x: Double(x) + Double(width) / 2, y: Double(y) + Double(height) / 2) }
}

/// Aspect presets of the crop inspector (Editor-crop-light.png: Free, 16:9, 4:3, 1:1; Original from the Phase 6 brief).
public enum CropAspect: String, CaseIterable, Sendable {
    case free, original, wide, standard, square

    public var title: String {
        switch self {
        case .free: "Free"
        case .original: "Original"
        case .wide: "16:9"
        case .standard: "4:3"
        case .square: "1:1"
        }
    }

    /// Width ÷ height, nil for Free.
    public func ratio(image: PixelRect) -> Double? {
        switch self {
        case .free: nil
        case .original: image.height > 0 ? Double(image.width) / Double(image.height) : nil
        case .wide: 16.0 / 9.0
        case .standard: 4.0 / 3.0
        case .square: 1
        }
    }
}

/// Crop rectangle maths, all in whole pixels inside the image.
public enum CropMath {
    public enum Corner: CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }
    public enum Field: Sendable { case x, y, width, height }

    /// Smallest crop, so a rectangle always stays grabbable.
    public static let minimumSize = 8

    /// A preset applied to the current crop: about the same area, the preset's ratio, the same centre,
    /// shrunk to fit and moved inside the image when needed.
    public static func apply(_ aspect: CropAspect, to rect: PixelRect, image: PixelRect) -> PixelRect {
        guard let r = aspect.ratio(image: image) else { return rect }
        let area = Double(rect.width * rect.height)
        var w = (area * r).squareRoot(), h = w / r
        let fit = min(1, Double(image.width) / w, Double(image.height) / h)
        w *= fit; h *= fit
        let width = max(1, min(image.width, Int(w.rounded())))
        let height = max(1, min(image.height, Int((Double(width) / r).rounded())))
        return centered(width: width, height: height, on: rect.center, image: image)
    }

    /// Drags `corner` to `point` (pixels), the opposite corner fixed. With a ratio the size follows it.
    public static func move(_ corner: Corner, of rect: PixelRect, to point: CGPoint, ratio: Double?, image: PixelRect) -> PixelRect {
        let anchor: CGPoint = switch corner {
        case .topLeft: CGPoint(x: rect.maxX, y: rect.maxY)
        case .topRight: CGPoint(x: rect.x, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.maxX, y: rect.y)
        case .bottomRight: CGPoint(x: rect.x, y: rect.y)
        }
        return span(from: anchor, to: point, ratio: ratio, image: image)
    }

    /// The rectangle between a fixed `anchor` and `point`, inside the image, at least `minimumSize`.
    public static func span(from anchor: CGPoint, to point: CGPoint, ratio: Double?, image: PixelRect) -> PixelRect {
        let left = point.x < anchor.x, up = point.y < anchor.y
        let maxW = left ? anchor.x - Double(image.x) : Double(image.maxX) - anchor.x
        let maxH = up ? anchor.y - Double(image.y) : Double(image.maxY) - anchor.y
        var w = min(abs(point.x - anchor.x), maxW), h = min(abs(point.y - anchor.y), maxH)
        if let r = ratio {
            if w / max(h, 0.001) > r { w = h * r } else { h = w / r }
            if w > maxW { w = maxW; h = w / r }
            if h > maxH { h = maxH; w = h * r }
        }
        let minimum = Double(minimumSize)
        w = max(w, min(minimum, maxW)); h = max(h, min(minimum, maxH))
        let width = Int(w.rounded()), height = Int(h.rounded())
        let x = left ? Int(anchor.x.rounded()) - width : Int(anchor.x.rounded())
        let y = up ? Int(anchor.y.rounded()) - height : Int(anchor.y.rounded())
        return clamp(PixelRect(x: x, y: y, width: width, height: height), image: image)
    }

    /// Moves without resizing, kept inside the image.
    public static func offset(_ rect: PixelRect, dx: Int, dy: Int, image: PixelRect) -> PixelRect {
        clamp(PixelRect(x: rect.x + dx, y: rect.y + dy, width: rect.width, height: rect.height), image: image)
    }

    /// An exact value typed into W, H, X or Y. Sizes keep the origin when they fit and move it when not;
    /// with a ratio the other side follows.
    public static func set(_ field: Field, to value: Int, of rect: PixelRect, ratio: Double?, image: PixelRect) -> PixelRect {
        var r = rect
        switch field {
        case .x: r.x = value
        case .y: r.y = value
        case .width:
            r.width = min(max(1, value), image.width)
            if let ratio {
                r.height = Int((Double(r.width) / ratio).rounded())
                if r.height > image.height { r.height = image.height; r.width = Int((Double(r.height) * ratio).rounded()) }
            }
        case .height:
            r.height = min(max(1, value), image.height)
            if let ratio {
                r.width = Int((Double(r.height) * ratio).rounded())
                if r.width > image.width { r.width = image.width; r.height = Int((Double(r.width) / ratio).rounded()) }
            }
        }
        return clamp(r, image: image)
    }

    /// Sizes capped to the image, then the origin moved so the rectangle lies inside it.
    public static func clamp(_ rect: PixelRect, image: PixelRect) -> PixelRect {
        var r = rect
        r.width = min(max(1, r.width), image.width)
        r.height = min(max(1, r.height), image.height)
        r.x = min(max(image.x, r.x), image.maxX - r.width)
        r.y = min(max(image.y, r.y), image.maxY - r.height)
        return r
    }

    static func centered(width: Int, height: Int, on center: CGPoint, image: PixelRect) -> PixelRect {
        clamp(PixelRect(x: Int((center.x - Double(width) / 2).rounded()), y: Int((center.y - Double(height) / 2).rounded()),
                        width: width, height: height), image: image)
    }
}

/// Background behind the image: the same set as window capture (Capture-window.png).
public enum PresentationBackground: String, Codable, CaseIterable, Sendable {
    case none, light, dark, wallpaper

    public var title: String {
        switch self {
        case .none: "None"
        case .light: "Light"
        case .dark: "Dark"
        case .wallpaper: "Wallpaper"
        }
    }

    /// Light and Dark: design/tokens.json light.bg and dark.win, as KappeCapture's WindowComposer.
    public static let lightColor: UInt32 = 0xFAF8F7
    public static let darkColor: UInt32 = 0x1F1F21
}

/// The inspector's Presentation section (Editor-light.png): Background and Padding None, 32, 64.
public struct Presentation: Codable, Equatable, Sendable {
    public static let paddingOptions = [0, 32, 64]

    public var background: PresentationBackground
    /// Points on every side.
    public var padding: Int

    public init(background: PresentationBackground = .none, padding: Int = 0) {
        self.background = background
        self.padding = padding
    }
}

/// Blur and pixelate strength. The design shows no options, so Light, Medium, Strong per the brief.
public enum EffectStrength: String, Codable, CaseIterable, Sendable {
    case light, medium, strong

    public var title: String {
        switch self {
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }

    /// Gaussian blur radius in points.
    public var blurRadius: CGFloat {
        switch self {
        case .light: 4
        case .medium: 8
        case .strong: 16
        }
    }

    /// Pixelate cell size in points.
    public var pixelSize: CGFloat {
        switch self {
        case .light: 6
        case .medium: 10
        case .strong: 16
        }
    }
}
