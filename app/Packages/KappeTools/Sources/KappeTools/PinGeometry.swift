// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// Size and position maths of a pinned capture (Tool-pin.png). Frames are AppKit screen rects
/// (origin bottom left); `natural` is the capture's real size in points (pixels ÷ scale).
public enum PinGeometry {
    /// A pin larger than this share of the screen's visible area opens scaled down to fit it.
    public static let screenFraction: CGFloat = 0.8
    /// Zoom limits, as a multiple of the natural size.
    public static let minimumZoom: CGFloat = 0.1
    public static let maximumZoom: CGFloat = 8
    /// The shorter side never gets smaller than this, so the pin stays grabbable.
    public static let minimumSide: CGFloat = 32

    public enum Corner: CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }

    /// The opening size: natural size, or scaled down (never up) to fit 80 % of `visible` in both directions.
    public static func fit(_ natural: CGSize, in visible: CGSize, fraction: CGFloat = screenFraction) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return natural }
        let s = min(1, visible.width * fraction / natural.width, visible.height * fraction / natural.height)
        return CGSize(width: (natural.width * s).rounded(), height: (natural.height * s).rounded())
    }

    /// The opening frame, centred on `visible`, moved by `cascade` steps of 24 pt down and right
    /// so several pins do not cover each other exactly.
    public static func initialFrame(natural: CGSize, visible: CGRect, cascade: Int = 0) -> CGRect {
        let size = fit(natural, in: visible.size)
        let step = CGFloat(cascade % 8) * 24
        let origin = CGPoint(x: (visible.midX - size.width / 2 + step).rounded(),
                             y: (visible.midY - size.height / 2 - step).rounded())
        return CGRect(origin: origin, size: size)
    }

    /// The current zoom: frame width ÷ natural width.
    public static func zoom(of frame: CGRect, natural: CGSize) -> CGFloat {
        natural.width > 0 ? frame.width / natural.width : 1
    }

    /// The frame at `zoom` (clamped to the limits), its aspect that of `natural`, with `anchor`
    /// (a point in screen coordinates) staying where it is on the image.
    public static func frame(_ frame: CGRect, natural: CGSize, zoom: CGFloat, around anchor: CGPoint) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return frame }
        let z = clampZoom(zoom, natural: natural)
        let size = CGSize(width: natural.width * z, height: natural.height * z)
        let fx = (anchor.x - frame.minX) / frame.width
        let fy = (anchor.y - frame.minY) / frame.height
        return CGRect(x: anchor.x - fx * size.width, y: anchor.y - fy * size.height, width: size.width, height: size.height)
    }

    /// Scroll or pinch: the zoom multiplied by `factor` around `anchor`.
    public static func zoomed(_ frame: CGRect, natural: CGSize, by factor: CGFloat, around anchor: CGPoint) -> CGRect {
        Self.frame(frame, natural: natural, zoom: zoom(of: frame, natural: natural) * factor, around: anchor)
    }

    /// Double-click: back to 100 %, keeping the centre.
    public static func actualSize(_ frame: CGRect, natural: CGSize) -> CGRect {
        Self.frame(frame, natural: natural, zoom: 1, around: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Dragging `corner` to `point`: the opposite corner stays, the aspect ratio of `natural` is kept,
    /// and the size follows whichever direction the pointer went further.
    public static func resize(_ frame: CGRect, corner: Corner, to point: CGPoint, natural: CGSize) -> CGRect {
        guard natural.width > 0, natural.height > 0 else { return frame }
        let anchor: CGPoint = switch corner {
        case .topLeft: CGPoint(x: frame.maxX, y: frame.minY)
        case .topRight: CGPoint(x: frame.minX, y: frame.minY)
        case .bottomLeft: CGPoint(x: frame.maxX, y: frame.maxY)
        case .bottomRight: CGPoint(x: frame.minX, y: frame.maxY)
        }
        let goesLeft = corner == .topLeft || corner == .bottomLeft
        let goesUp = corner == .topLeft || corner == .topRight
        let w = max(0, goesLeft ? anchor.x - point.x : point.x - anchor.x)
        let h = max(0, goesUp ? point.y - anchor.y : anchor.y - point.y)
        let z = clampZoom(max(w / natural.width, h / natural.height), natural: natural)
        let size = CGSize(width: natural.width * z, height: natural.height * z)
        return CGRect(x: goesLeft ? anchor.x - size.width : anchor.x,
                      y: goesUp ? anchor.y : anchor.y - size.height,
                      width: size.width, height: size.height)
    }

    /// The corner within `hit` points of `point`, if any.
    public static func corner(at point: CGPoint, in frame: CGRect, hit: CGFloat = 14) -> Corner? {
        let left = point.x - frame.minX <= hit, right = frame.maxX - point.x <= hit
        let bottom = point.y - frame.minY <= hit, top = frame.maxY - point.y <= hit
        switch (left, right, top, bottom) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        default: return nil
        }
    }

    /// The controls bar under the image, right-aligned, `gap` below; above the image when there is
    /// no room below on `visible`.
    /// The pin's opacity range: never fully transparent.
    public static let opacityRange: ClosedRange<Double> = 0.1...1

    /// ⌘↑ / ⌘↓ (and VoiceOver's adjust): opacity up or down by `step` (10 %), on whole percent, within
    /// `opacityRange`.
    public static func opacity(_ value: Double, steppedBy step: Double) -> Double {
        let next = ((value + step) * 100).rounded() / 100
        return min(max(next, opacityRange.lowerBound), opacityRange.upperBound)
    }

    public static func barOrigin(image: CGRect, bar: CGSize, visible: CGRect, gap: CGFloat = 8) -> CGPoint {
        let x = min(max(image.maxX - bar.width, visible.minX), visible.maxX - bar.width)
        let below = image.minY - gap - bar.height
        let y = below >= visible.minY ? below : image.maxY + gap
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    static func clampZoom(_ zoom: CGFloat, natural: CGSize) -> CGFloat {
        let shorter = min(natural.width, natural.height)
        let floor = shorter > 0 ? max(minimumZoom, minimumSide / shorter) : minimumZoom
        return min(max(zoom, min(floor, 1)), maximumZoom)
    }
}
