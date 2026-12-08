// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Values of the capture overlay, toolbar and countdown, taken from the design sources of
/// Capture.png, Capture-window.png and Capture-timer.png. The overlay is always dark.
enum CaptureStyle {
    // Colours used by the three capture designs.
    static let text = NSColor(hex: 0xF7F4F2)          // overlay text, selected segment, handles
    static let secondary = NSColor(hex: 0xA8A3A6)     // hints, labels
    static let ink = NSColor(hex: 0x0B0B0B)           // size label, selected text
    static let surface = NSColor(hex: 0x2C2C2E)       // dark s1: toolbar, window label
    static let track = NSColor(hex: 0x3A3A3C)         // dark s2: segment track, Esc key
    static let dim = NSColor(white: 0, alpha: 0.5)    // outside the selection / window
    static let countdownDim = NSColor(white: 0, alpha: 0.35)
    static let panelOpacity = 0.95                    // rgba(44,44,46,.95)
    static let panelBorder = Color.white.opacity(0.08)
    static let countdownBorder = Color.white.opacity(0.1)
    static let divider = Color.white.opacity(0.14)

    // Selection (Capture.png)
    static let selectionBorder: CGFloat = 1.5
    static let handleSize: CGFloat = 8
    static let handleRadius: CGFloat = 2
    static let sizeLabelOffset: CGFloat = 10          // below the selection
    static let sizeLabelGap: CGFloat = 6
    static let sizeLabelPadding = NSEdgeInsets(top: 5, left: 9, bottom: 5, right: 9)
    static let sizeLabelRadius: CGFloat = 7

    // Window and display highlight (Capture-window.png)
    static let highlightBorder: CGFloat = 3
    static let windowLabelInset: CGFloat = 16
    static let windowLabelPadding = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    static let windowLabelRadius: CGFloat = 8
    static let windowLabelGap: CGFloat = 8

    // Element snapping (Capture-element.png): 2 pt glow border, label 12 pt below.
    static let elementBorder: CGFloat = 2
    static let elementLabelOffset: CGFloat = 12

    // Toolbar
    static let toolbarBottom: CGFloat = 40

    /// captureFrameCSS: conic-gradient(from 200deg, #F2C1DD, #F7C6A7, #FCCB45, #F7C6A7, #F2C1DD).
    /// CSS 0deg points up; CG angle 0 points right, so 200deg becomes 110deg (y grows down in the overlay).
    static let frameAngle: CGFloat = 110 * .pi / 180
    static let frameStops: [UInt32] = [0xF2C1DD, 0xF7C6A7, 0xFCCB45, 0xF7C6A7, 0xF2C1DD]
    /// The conic gradient as wedges, one per 2 degrees (precise enough for a 1.5 or 3 pt line).
    static let frameWedges: [CGColor] = (0..<180).map { k in
        let t = (CGFloat(k) + 0.5) / 180 * CGFloat(frameStops.count - 1)
        let i = min(Int(t), frameStops.count - 2)
        let f = t - CGFloat(i)
        func c(_ hex: UInt32, _ shift: UInt32) -> CGFloat { CGFloat((hex >> shift) & 0xFF) / 255 }
        let a = frameStops[i], b = frameStops[i + 1]
        return CGColor(srgbRed: c(a, 16) + (c(b, 16) - c(a, 16)) * f,
                       green: c(a, 8) + (c(b, 8) - c(a, 8)) * f,
                       blue: c(a, 0) + (c(b, 0) - c(a, 0)) * f, alpha: 1)
    }

    static func geist(_ weight: Weight, _ size: CGFloat) -> NSFont {
        NSFont(name: weight.rawValue, size: size) ?? .systemFont(ofSize: size)
    }

    enum Weight: String {
        case regular = "Geist-Regular", medium = "Geist-Medium", semibold = "Geist-SemiBold"
    }
}

extension Color {
    init(_ ns: NSColor) { self.init(nsColor: ns) }
}

/// Drawing helpers shared by the overlay chrome.
enum CaptureDrawing {
    /// Strokes `rect` with the glow conic gradient, the line lying inside the rect.
    static func glowBorder(_ rect: CGRect, width: CGFloat, in ctx: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        ctx.saveGState()
        ctx.addRect(rect.insetBy(dx: width / 2, dy: width / 2))
        ctx.setLineWidth(width)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = hypot(rect.width, rect.height) + 4
        let step = 2 * CGFloat.pi / CGFloat(CaptureStyle.frameWedges.count)
        for (k, color) in CaptureStyle.frameWedges.enumerated() {
            // Angles grow clockwise on screen because y grows down, as CSS conic gradients do.
            let a0 = CaptureStyle.frameAngle + CGFloat(k) * step
            let a1 = a0 + step * 1.05   // slight overlap, no hairline gaps
            ctx.move(to: center)
            ctx.addLine(to: CGPoint(x: center.x + radius * cos(a0), y: center.y + radius * sin(a0)))
            ctx.addLine(to: CGPoint(x: center.x + radius * cos(a1), y: center.y + radius * sin(a1)))
            ctx.closePath()
            ctx.setFillColor(color)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    /// Dims `bounds` except `hole`.
    static func dim(_ bounds: CGRect, except hole: CGRect?, in ctx: CGContext) {
        ctx.setFillColor(CaptureStyle.dim.cgColor)
        ctx.addRect(bounds)
        if let hole, hole.width > 0, hole.height > 0 { ctx.addRect(hole) }
        ctx.fillPath(using: .evenOdd)
    }

    /// A label pill: text runs on a filled rounded rect. Returns its size without drawing when `origin` is nil.
    struct Pill {
        let runs: [NSAttributedString]
        let padding: NSEdgeInsets
        let gap: CGFloat
        let radius: CGFloat
        let fill: NSColor

        private var lineHeight: CGFloat {
            runs.compactMap { $0.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }
                .map { $0.ascender - $0.descender + $0.leading }.max() ?? 0   // Geist 1.3 × size, as CSS "normal"
        }

        var size: CGSize {
            let text = runs.map { ceil($0.size().width) }.reduce(0, +) + gap * CGFloat(max(0, runs.count - 1))
            return CGSize(width: text + padding.left + padding.right, height: lineHeight + padding.top + padding.bottom)
        }

        func draw(at origin: CGPoint, in ctx: CGContext) {
            let rect = CGRect(origin: origin, size: size)
            ctx.setFillColor(fill.cgColor)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
            var x = rect.minX + padding.left
            for run in runs {
                let h = run.size().height
                run.draw(at: CGPoint(x: x, y: rect.minY + padding.top + (lineHeight - h) / 2))
                x += ceil(run.size().width) + gap
            }
        }
    }

    static func run(_ string: String, _ weight: CaptureStyle.Weight, color: NSColor, size: CGFloat = 12) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: CaptureStyle.geist(weight, size), .foregroundColor: color])
    }
}
