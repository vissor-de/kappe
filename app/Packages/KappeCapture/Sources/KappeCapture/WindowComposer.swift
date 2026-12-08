// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore

/// Puts a window capture on the background and padding chosen in the window toolbar
/// (Capture-window.png). The window keeps its own transparent rounded corners and no shadow.
public enum WindowComposer {
    public struct Layout: Equatable, Sendable {
        /// Output size in pixels.
        public let canvas: CGSize
        /// Where the window image goes, in pixels, top-left origin.
        public let window: CGRect
    }

    /// Light and Dark backgrounds: design/tokens.json light.bg and dark.win.
    public static let lightBackground: UInt32 = 0xFAF8F7
    public static let darkBackground: UInt32 = 0x1F1F21

    /// Canvas = window plus `padding` points on every side, in pixels at `scale`.
    public static func layout(windowPixels: CGSize, scale: Double, padding: Int) -> Layout {
        let inset = (CGFloat(max(0, padding)) * CGFloat(scale)).rounded()
        let canvas = CGSize(width: windowPixels.width + 2 * inset, height: windowPixels.height + 2 * inset)
        return Layout(canvas: canvas, window: CGRect(origin: CGPoint(x: inset, y: inset), size: windowPixels))
    }

    /// Rect that fills `canvas` with an image of `imageSize`, keeping its aspect ratio, centred
    /// (the overflow is cropped, as the desktop shows a wallpaper).
    public static func aspectFill(_ imageSize: CGSize, in canvas: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        let factor = max(canvas.width / imageSize.width, canvas.height / imageSize.height)
        let size = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
        return CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Composes the final image. With no background and no padding the window image comes back as is.
    /// `wallpaper` is used for `.wallpaper`; without one that option falls back to Dark.
    public static func compose(window: CGImage, scale: Double, background: WindowBackground,
                               padding: Int, wallpaper: CGImage?) -> CGImage? {
        if background == .none && padding == 0 { return window }
        let layout = layout(windowPixels: CGSize(width: window.width, height: window.height), scale: scale, padding: padding)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: Int(layout.canvas.width), height: Int(layout.canvas.height),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let canvasRect = CGRect(origin: .zero, size: layout.canvas)
        ctx.interpolationQuality = .high

        switch background {
        case .none:
            break   // transparent padding
        case .light:
            ctx.setFillColor(color(lightBackground))
            ctx.fill(canvasRect)
        case .dark:
            ctx.setFillColor(color(darkBackground))
            ctx.fill(canvasRect)
        case .wallpaper:
            if let wallpaper {
                let fill = aspectFill(CGSize(width: wallpaper.width, height: wallpaper.height), in: layout.canvas)
                ctx.draw(wallpaper, in: flip(fill, height: layout.canvas.height))
            } else {
                ctx.setFillColor(color(darkBackground))
                ctx.fill(canvasRect)
            }
        }
        ctx.draw(window, in: flip(layout.window, height: layout.canvas.height))
        return ctx.makeImage()
    }

    /// CGContext has a bottom-left origin; layouts are top-left.
    static func flip(_ rect: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    static func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
