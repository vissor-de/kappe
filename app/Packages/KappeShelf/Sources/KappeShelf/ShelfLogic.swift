// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore

/// Shelf geometry from Shelf.png.
public enum ShelfLayout {
    public static let width: CGFloat = 240
    public static let padding: CGFloat = 16
    public static let border: CGFloat = 1
    public static let radius: CGFloat = 16
    /// From the screen edge and from below the menu bar.
    public static let margin: CGFloat = 16
    public static let headerHeight: CGFloat = 24
    /// Between header and list, and between tiles.
    public static let gap: CGFloat = 14
    /// The inner width (240 − 2 × 16 padding − 2 × 1 border = 206), at the design's 208 × 130
    /// aspect ratio (1.6), so nothing overflows the panel.
    public static let tileSize = CGSize(width: 206, height: 206.0 * 130.0 / 208.0)
    /// Between a tile and its caption.
    public static let captionGap: CGFloat = 6

    /// Height of the tile list with `count` tiles, captions `captionHeight` tall.
    public static func listHeight(count: Int, captionHeight: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        let tile = tileSize.height + captionGap + captionHeight
        return CGFloat(count) * tile + CGFloat(count - 1) * gap
    }

    /// Panel height: everything shown if it fits in `available`, else `available` and the list scrolls.
    public static func panelHeight(count: Int, captionHeight: CGFloat, available: CGFloat) -> CGFloat {
        let list = listHeight(count: count, captionHeight: captionHeight)
        let content = headerHeight + (count > 0 ? gap + list : 0)
        return min(content + 2 * (padding + border), available)
    }

    /// Panel frame in AppKit screen coordinates, at the top of `visibleFrame` on the chosen side.
    public static func panelFrame(height: CGFloat, visibleFrame: CGRect, position: ShelfPosition) -> CGRect {
        let x = position == .right ? visibleFrame.maxX - margin - width : visibleFrame.minX + margin
        return CGRect(x: x, y: visibleFrame.maxY - margin - height, width: width, height: height)
    }

    /// Room for the panel on a screen: its visible frame less the margins above and below.
    public static func availableHeight(visibleFrame: CGRect) -> CGFloat {
        visibleFrame.height - 2 * margin
    }
}

/// Caption under a tile until Apple Intelligence titles arrive (Phase 10): "Fennick, 11:05",
/// or "Capture 11.05" when the source app is unknown.
public enum ShelfTitle {
    public static func fallback(for capture: Capture, calendar: Calendar = .current) -> String {
        if let title = capture.displayTitle { return title }   // the user's title, else Apple Intelligence's
        let c = calendar.dateComponents([.hour, .minute], from: capture.createdAt)
        let h = String(format: "%02d", c.hour ?? 0), m = String(format: "%02d", c.minute ?? 0)
        if let app = capture.sourceAppName, !app.isEmpty { return "\(app), \(h):\(m)" }
        return "Capture \(h).\(m)"
    }
}

/// Finder-style selection: click selects one, Cmd-click toggles, Shift-click extends from the anchor.
public struct ShelfSelection: Equatable, Sendable {
    public private(set) var selected: Set<UUID> = []
    public private(set) var anchor: UUID?
    /// Where the keyboard is: the last capture clicked or moved to.
    public private(set) var cursor: UUID?

    public init() {}

    /// ↑ ↓ from the keyboard (`step` −1 or +1, in `order`): the next capture becomes the selection; with
    /// `extend` (Shift) the selection runs from the anchor to it. With no cursor, ↓ starts at the first capture
    /// and ↑ at the last. Returns the capture moved to.
    @discardableResult
    public mutating func move(by step: Int, extend: Bool, order: [UUID]) -> UUID? {
        guard !order.isEmpty else { return nil }
        let next: Int
        if let cursor, let index = order.firstIndex(of: cursor) {
            next = min(max(index + step, 0), order.count - 1)
        } else {
            next = step >= 0 ? 0 : order.count - 1
        }
        let id = order[next]
        if extend, let anchor, let a = order.firstIndex(of: anchor) {
            selected = Set(order[min(a, next)...max(a, next)])
        } else {
            selected = [id]
            anchor = id
        }
        cursor = id
        return id
    }

    public enum Modifier: Sendable { case none, command, shift }

    /// `order` is the Shelf's current order (newest first).
    public mutating func click(_ id: UUID, modifier: Modifier, order: [UUID]) {
        if modifier != .shift { cursor = id }
        switch modifier {
        case .none:
            selected = [id]
            anchor = id
        case .command:
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            anchor = id
        case .shift:
            cursor = id
            guard let anchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) else {
                selected = [id]
                self.anchor = id
                return
            }
            selected = Set(order[min(a, b)...max(a, b)])
        }
    }

    /// The ids a drag or action applies to: the selection if `id` is in it, otherwise `id` alone.
    public func targets(for id: UUID, order: [UUID]) -> [UUID] {
        selected.contains(id) ? order.filter { selected.contains($0) } : [id]
    }

    /// Drops ids that are no longer on the Shelf.
    public mutating func keep(only ids: [UUID]) {
        selected.formIntersection(ids)
        if let anchor, !ids.contains(anchor) { self.anchor = nil }
        if let cursor, !ids.contains(cursor) { self.cursor = nil }
    }

    public mutating func clear() {
        selected = []
        anchor = nil
        cursor = nil
    }

    /// Everything in `order`, in one step (the anchor is the last item, as clicking through them would leave it).
    public mutating func selectAll(_ order: [UUID]) {
        selected = Set(order)
        anchor = order.last
        cursor = order.last
    }
}

/// The Shelf's keys while its panel has keyboard focus (VoiceOver moved there, or a click): ↑ ↓ move
/// (Shift extends), Return edits, ⌘C copies, ⇧⌘C copies for AI, P pins, S stars, Delete moves to the Trash,
/// ⌘A selects all, Escape hides the Shelf.
public enum ShelfKeyCommand: Equatable, Sendable {
    case move(step: Int, extend: Bool)
    case edit, copy, copyForAI, pin, star, delete, selectAll, hide

    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let shift = Modifiers(rawValue: 1)
        public static let control = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// `keyCode` is the virtual key code, `characters` the key without modifiers (layout aware).
    public static func command(keyCode: Int, characters: String?, modifiers: Modifiers) -> ShelfKeyCommand? {
        switch keyCode {
        case 125 where modifiers.subtracting(.shift).isEmpty: return .move(step: 1, extend: modifiers.contains(.shift))
        case 126 where modifiers.subtracting(.shift).isEmpty: return .move(step: -1, extend: modifiers.contains(.shift))
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: return .edit
        case 51 where modifiers.subtracting(.command).isEmpty, 117 where modifiers.subtracting(.command).isEmpty: return .delete
        case 53 where modifiers.isEmpty: return .hide
        default: break
        }
        switch (characters?.lowercased(), modifiers) {
        case ("c", [.command]): return .copy
        case ("c", [.shift, .command]): return .copyForAI
        case ("a", [.command]): return .selectAll
        case ("p", []): return .pin
        case ("s", []): return .star
        default: return nil
        }
    }
}
