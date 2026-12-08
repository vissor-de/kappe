// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// Grab text (Tool-text.png): the crop of the frozen frame under the selection, the text a button
/// copies, and the line highlights.
public enum TextGrab {
    /// The selection (display points, top-left origin) in the frame's pixels: rounded to whole
    /// pixels, inside the image. Nil when nothing is left.
    public static func pixelRect(for selection: CGRect, displaySize: CGSize, imageSize: CGSize) -> CGRect? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let s = selection.standardized.intersection(CGRect(origin: .zero, size: displaySize))
        guard !s.isNull, s.width > 0, s.height > 0 else { return nil }
        let sx = imageSize.width / displaySize.width, sy = imageSize.height / displaySize.height
        let minX = max(0, (s.minX * sx).rounded()), minY = max(0, (s.minY * sy).rounded())
        let maxX = min(imageSize.width, (s.maxX * sx).rounded()), maxY = min(imageSize.height, (s.maxY * sy).rounded())
        guard maxX - minX >= 1, maxY - minY >= 1 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The part of `image` under the selection.
    public static func crop(_ image: CGImage, selection: CGRect, displaySize: CGSize) -> CGImage? {
        pixelRect(for: selection, displaySize: displaySize, imageSize: CGSize(width: image.width, height: image.height))
            .flatMap { image.cropping(to: $0) }
    }

    /// "Keep line breaks", and what is copied at once: one line per recognised line.
    public static func withLineBreaks(_ lines: [String]) -> String {
        cleaned(lines).joined(separator: "\n")
    }

    /// "Copy as one line": the lines joined with single spaces.
    public static func oneLine(_ lines: [String]) -> String {
        cleaned(lines).joined(separator: " ")
    }

    /// The result panel's title: "4 lines copied".
    public static func title(lineCount: Int) -> String {
        lineCount == 1 ? "1 line copied" : "\(lineCount) lines copied"
    }

    /// Line highlights in selection-local points (top-left origin) from Vision boxes (normalised,
    /// bottom-left origin), grown by `padding`, kept inside the selection, on whole points.
    public static func highlights(_ boxes: [CGRect], selectionSize size: CGSize,
                                  padding: CGSize = CGSize(width: 4, height: 4)) -> [CGRect] {
        let bounds = CGRect(origin: .zero, size: size)
        return boxes.compactMap { b in
            let r = CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height,
                           width: b.width * size.width, height: b.height * size.height)
                .insetBy(dx: -padding.width, dy: -padding.height)
                .intersection(bounds)
            guard !r.isNull, !r.isEmpty else { return nil }
            return CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
        }
    }

    private static func cleaned(_ lines: [String]) -> [String] {
        lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
