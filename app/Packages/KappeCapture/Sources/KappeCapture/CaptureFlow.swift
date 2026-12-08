// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import KappeCore

/// Modes of the capture overlay (the toolbar in Capture.png). Keys 1, 2, 3, 4.
public enum CaptureMode: Sendable, CaseIterable {
    case region, window, fullScreen
    /// Scrolling capture (Scrolling.png): a region selected as in region mode; on release the
    /// overlay closes and the region is captured live while the user scrolls.
    case scrolling
    /// The colour picker (Tool-colour.png): the frozen frame with the loupe, no capture.
    case colour
    /// The measure tool (Tool-measure.png): distances on the frozen frame, no capture.
    case measure
    /// Grab text (Tool-text.png): a region selected as in region mode; on release its text is read.
    case text

    /// Region, Scrolling and Grab text select a rectangle the same way (drag, ⌘ snapping).
    public var selectsRegion: Bool { self == .region || self == .scrolling || self == .text }
}

/// Self-timer. T steps through off, 3 s, 5 s, 10 s.
public enum CaptureTimer: Int, Sendable, CaseIterable {
    case off = 0, three = 3, five = 5, ten = 10

    public var next: CaptureTimer {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    public var seconds: Int { rawValue }
}

/// The self-timer countdown as a state machine, driven by one `tick()` per second.
public struct Countdown: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Shows `remaining` (3, 2, 1).
        case counting(remaining: Int)
        /// Time is up: take the capture.
        case fire
        case cancelled
    }

    public private(set) var state: State

    /// A countdown of 0 seconds fires at once.
    public init(seconds: Int) {
        state = seconds > 0 ? .counting(remaining: seconds) : .fire
    }

    /// One second passed.
    @discardableResult
    public mutating func tick() -> State {
        if case let .counting(remaining) = state {
            state = remaining > 1 ? .counting(remaining: remaining - 1) : .fire
        }
        return state
    }

    /// Escape. Has no effect once the countdown fired.
    @discardableResult
    public mutating func cancel() -> State {
        if case .counting = state { state = .cancelled }
        return state
    }
}

/// Repeat Last Region: what to do with the stored region given the displays attached now.
public enum RepeatRegion {
    public enum Plan: Equatable, Sendable {
        /// Capture this rect (points, clamped to the display) on this display.
        case capture(displayID: CGDirectDisplayID, rect: CGRect)
        /// No usable last region (none stored, display gone, or nothing left after clamping):
        /// start a normal region capture.
        case selectRegion
    }

    /// `displays` maps each attached display to its size in points.
    public static func plan(for last: LastRegion?, displays: [CGDirectDisplayID: CGSize]) -> Plan {
        guard let last, let size = displays[last.displayID] else { return .selectRegion }
        let bounds = CGRect(origin: .zero, size: size)
        let rect = CGRect(x: last.x, y: last.y, width: last.width, height: last.height).standardized.intersection(bounds)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return .selectRegion }
        return .capture(displayID: last.displayID, rect: rect)
    }

    public static func lastRegion(displayID: CGDirectDisplayID, rect: CGRect) -> LastRegion {
        LastRegion(displayID: displayID, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}
