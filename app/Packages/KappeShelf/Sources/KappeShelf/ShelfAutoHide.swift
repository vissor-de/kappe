// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// When the Shelf hides itself. Pure state: the app feeds it events with the time they happened
/// (seconds on any steady clock) and hides the Shelf once `shouldHide(at:)` says so.
///
/// - A capture shows the Shelf and starts the 6 s timer; another capture while it shows starts it again.
/// - "Show Shelf" from the menu panel shows it with no timer, until the pointer has been over it and left.
/// - The pointer over the Shelf, a drag out of it, or its context menu pause the timer; when the last of
///   them ends it starts again from 6 s. (Tiles can only be selected with the pointer over the Shelf, so a
///   selection under the pointer is the pointer hold.)
/// - Switched off in Settings there is never a timer. Hiding never removes captures from the Shelf.
public struct ShelfAutoHide: Equatable, Sendable {
    /// From the brief: 6 s after the capture lands, then a 0.2 s fade.
    public static let delay: TimeInterval = 6
    public static let fadeDuration: TimeInterval = 0.2

    public enum Opening: Sendable { case capture, menu }
    /// keyboard: the panel has keyboard focus (VoiceOver moved there).
    public enum Hold: Hashable, Sendable { case pointer, drag, menu, keyboard }

    public private(set) var enabled: Bool
    /// When the Shelf should hide; nil while nothing is counting down.
    public private(set) var deadline: TimeInterval?
    public private(set) var holds: Set<Hold> = []
    /// Opened from the menu: no timer until the pointer has left the Shelf once.
    public private(set) var waitingForPointer = false
    private var visible = false

    public init(enabled: Bool) { self.enabled = enabled }

    /// The Shelf came up (or was already up and a capture or "Show Shelf" arrived).
    public mutating func opened(_ how: Opening, at now: TimeInterval) {
        visible = true
        waitingForPointer = how == .menu
        rearm(at: now)
    }

    public mutating func began(_ hold: Hold, at now: TimeInterval) {
        guard visible else { return }
        holds.insert(hold)
        rearm(at: now)
    }

    public mutating func ended(_ hold: Hold, at now: TimeInterval) {
        guard visible, holds.remove(hold) != nil else { return }
        if hold == .pointer { waitingForPointer = false }
        rearm(at: now)
    }

    /// Settings › General › "Hide the Shelf automatically" changed.
    public mutating func setEnabled(_ on: Bool, at now: TimeInterval) {
        enabled = on
        rearm(at: now)
    }

    /// The Shelf went away (timer, Hide Shelf, Clear): nothing counts down and nothing is held.
    public mutating func hidden() {
        visible = false
        holds = []
        waitingForPointer = false
        deadline = nil
    }

    public func shouldHide(at now: TimeInterval) -> Bool {
        guard let deadline else { return false }
        return now >= deadline
    }

    private mutating func rearm(at now: TimeInterval) {
        deadline = visible && enabled && holds.isEmpty && !waitingForPointer ? now + Self.delay : nil
    }
}
