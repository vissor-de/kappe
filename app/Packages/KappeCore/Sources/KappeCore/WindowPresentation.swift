// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

/// What it takes to bring a Kappe window to the front, decided from the state of the app and the window.
/// The app's WindowPresenter reads the state, asks `plan(for:)` and carries the plan out in this order:
/// policy, menu panel, activation, placement, ordering front, key once active.
///
/// Kappe is a menu bar app (accessory policy), and its menu panel and Shelf are non-activating panels, so
/// Kappe is usually not the active app when a window opens. macOS 14+ activates cooperatively: `NSApp.activate()`
/// is honoured when the request follows the user's own input in Kappe (a click in its panel, status item,
/// Shelf or toast, or one of its shortcuts), and arrives asynchronously. The window is ordered front at once
/// and made key when Kappe becomes active; if Kappe is still inactive after `fallbackDelay`, it asks once more
/// through NSRunningApplication.
public enum WindowPresentation {
    public enum Policy: Equatable, Sendable { case regular, accessory }

    public enum Activation: Equatable, Sendable {
        /// Kappe is already the active app.
        case none
        /// `NSApp.activate()`: cooperative activation, honoured after the user's input in Kappe.
        case cooperative
    }

    /// Where the window goes before it is ordered front.
    public enum Placement: Equatable, Sendable {
        /// Where it is (already open where the user is, or reopened on the same display).
        case keep
        /// Centred on the display under the pointer (new window, or reopened from another display).
        case centerOnPointerScreen
        /// Open on another Space: brought to the user's current Space for this one opening (moveToActiveSpace).
        case moveToActiveSpace
    }

    public struct State: Equatable, Sendable {
        /// A Debug benchmark run: the window stays concealed and Kappe never activates.
        public var concealed: Bool
        /// The window needs Kappe as a regular app (the Library: Dock icon and menus).
        public var needsRegularPolicy: Bool
        public var policy: Policy
        public var menuPanelOpen: Bool
        public var appActive: Bool
        /// On screen on some Space (false for a new, closed or minimised window).
        public var windowVisible: Bool
        public var windowMinimized: Bool
        public var windowOnActiveSpace: Bool
        /// The window's display is the one under the pointer.
        public var windowOnPointerScreen: Bool
        /// The caller wants a new window centred.
        public var center: Bool

        public init(concealed: Bool = false, needsRegularPolicy: Bool = false, policy: Policy = .accessory,
                    menuPanelOpen: Bool = false, appActive: Bool = false, windowVisible: Bool = false,
                    windowMinimized: Bool = false, windowOnActiveSpace: Bool = true,
                    windowOnPointerScreen: Bool = true, center: Bool = false) {
            self.concealed = concealed
            self.needsRegularPolicy = needsRegularPolicy
            self.policy = policy
            self.menuPanelOpen = menuPanelOpen
            self.appActive = appActive
            self.windowVisible = windowVisible
            self.windowMinimized = windowMinimized
            self.windowOnActiveSpace = windowOnActiveSpace
            self.windowOnPointerScreen = windowOnPointerScreen
            self.center = center
        }
    }

    public struct Plan: Equatable, Sendable {
        /// Step 1: switch to the regular policy before activating (a policy change after it is ignored for ordering).
        public var setRegularPolicy: Bool
        /// Step 2: close the menu panel.
        public var closeMenuPanel: Bool
        /// Step 3.
        public var activation: Activation
        public var deminiaturize: Bool
        public var placement: Placement
        /// Step 5: Kappe is not active yet; make the window key when it becomes active.
        public var awaitActivation: Bool
        /// Benchmark: order front without activating or making key.
        public var concealOnly: Bool

        public init(setRegularPolicy: Bool = false, closeMenuPanel: Bool = false, activation: Activation = .none,
                    deminiaturize: Bool = false, placement: Placement = .keep, awaitActivation: Bool = false,
                    concealOnly: Bool = false) {
            self.setRegularPolicy = setRegularPolicy
            self.closeMenuPanel = closeMenuPanel
            self.activation = activation
            self.deminiaturize = deminiaturize
            self.placement = placement
            self.awaitActivation = awaitActivation
            self.concealOnly = concealOnly
        }
    }

    /// How long to wait for the cooperative activation before asking again through NSRunningApplication.
    public static let fallbackDelay: Duration = .milliseconds(300)

    public static func plan(for state: State) -> Plan {
        if state.concealed {
            return Plan(placement: state.center ? .centerOnPointerScreen : .keep, concealOnly: true)
        }
        var plan = Plan()
        plan.setRegularPolicy = state.needsRegularPolicy && state.policy != .regular
        plan.closeMenuPanel = state.menuPanelOpen
        plan.activation = state.appActive ? .none : .cooperative
        plan.awaitActivation = !state.appActive
        plan.deminiaturize = state.windowMinimized
        plan.placement = placement(for: state)
        return plan
    }

    static func placement(for state: State) -> Placement {
        if state.windowVisible {
            // Already open: on another Space it comes to the user's Space; where it is, it stays.
            return state.windowOnActiveSpace ? .keep : .moveToActiveSpace
        }
        // Minimised: back where it was (the Dock brings it back to its own place).
        if state.windowMinimized { return state.windowOnActiveSpace ? .keep : .moveToActiveSpace }
        // New, or reopened after closing: on the display where the user is.
        if state.center || !state.windowOnPointerScreen { return .centerOnPointerScreen }
        return .keep
    }

    /// `frame` centred in `visibleFrame` (a display's area without the menu bar and Dock), kept inside it.
    /// The vertical position follows NSWindow.center(): a little above the middle.
    public static func centered(_ frame: CGRect, in visibleFrame: CGRect) -> CGRect {
        let width = min(frame.width, visibleFrame.width)
        let height = min(frame.height, visibleFrame.height)
        let x = visibleFrame.midX - width / 2
        let spare = visibleFrame.height - height
        let y = visibleFrame.minY + spare * 2 / 3
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }
}
