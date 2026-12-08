// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// Sizes and placement of the colour picker's loupe and panel (Tool-colour.png). Region capture has no magnifier.
public enum MagnifierLayout {
    public struct Lens: Sendable {
        /// Pixels across (odd).
        public let cells: Int
        /// Inside the border.
        public let diameter: CGFloat
        public let border: CGFloat
        /// Centre pixel outline, from the design.
        public let outline: CGFloat

        public var outerSize: CGFloat { diameter + 2 * border }
        /// Cell side: the inner size less the 1 pt gaps.
        public var cellSize: CGFloat { (diameter - CGFloat(cells - 1)) / CGFloat(cells) }
    }

    /// Tool-colour.png: 160 pt inside a 2 pt border, 11 × 11 pixels, 1 pt gaps, a 16 pt outline.
    public static let colour = Lens(cells: 11, diameter: 160, border: 2, outline: 16)

    /// Tool-colour.png: the panel sits 16 pt beside the loupe, top-aligned.
    public static let panelGap: CGFloat = 16

    /// Colour mode: the loupe centred on the cursor; the panel right of it, or left when it would not fit,
    /// its top level with the loupe's and kept inside `bounds`.
    public static func colourFrames(cursor: CGPoint, panelSize: CGSize, bounds: CGRect,
                                    lens: Lens = colour) -> (loupe: CGRect, panel: CGRect) {
        let side = lens.outerSize
        let loupe = CGRect(x: cursor.x - side / 2, y: cursor.y - side / 2, width: side, height: side)
        var x = loupe.maxX + panelGap
        if x + panelSize.width > bounds.maxX { x = loupe.minX - panelGap - panelSize.width }
        x = min(max(bounds.minX, x), bounds.maxX - panelSize.width)
        let y = min(max(bounds.minY, loupe.minY), bounds.maxY - panelSize.height)
        return (loupe, CGRect(origin: CGPoint(x: x, y: y), size: panelSize))
    }
}
