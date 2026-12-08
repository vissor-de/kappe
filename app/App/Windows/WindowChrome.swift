// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// The title bar of a window whose SwiftUI content draws its own header (the editor, the Library).
///
/// No NSToolbar: on macOS 26 and later even an empty unified toolbar draws a glass bar, 66 pt tall, over
/// the top of the content, and it hid the headers under it. Instead the title bar is transparent, its own
/// blur is hidden, it is made as tall as the design's traffic-light row, and the window's traffic lights
/// are placed where the design draws them. `ChromeHostingView` places them again after every layout
/// (AppKit lays the title bar out again on resize); `WindowDragArea` lets the header move the window.
@MainActor
enum WindowChrome {
    /// Where a design puts the traffic lights: 12 pt lights 8 pt apart, the first one's left edge
    /// `inset` from the window's left edge, their centres `centreY` below its top.
    struct TrafficLights {
        var inset: CGFloat = 20
        var centreY: CGFloat
        static let size: CGFloat = 12
        static let gap: CGFloat = 8

        /// Width of the three lights, for the room a header leaves them.
        static var width: CGFloat { 3 * size + 2 * gap }
    }

    /// Puts `host` in the window and makes the window exactly `size` (content runs under the title bar).
    ///
    /// A hosting view that is itself the window's content view resizes the window to its content plus a
    /// title bar (NSHostingView.updateAnimatedWindowSize, whatever sizingOptions say), and setContentSize adds
    /// a title bar's height too: both made windows 32 pt taller than designed. Inside a plain container, and
    /// with the frame set directly, the window is the design's size.
    static func install(_ host: NSView, in window: NSWindow, size: NSSize) {
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
    }

    /// A transparent, hidden title bar without a toolbar.
    static func configure(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbar = nil
    }

    /// Makes the title bar `2 × centreY` tall (so the lights sit inside it and take clicks), hides its blur,
    /// and moves the traffic lights to the design's place. Changes nothing when everything is in place.
    static func place(_ lights: TrafficLights, in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview, let container = titlebar.superview else { return }
        let height = 2 * lights.centreY
        let containerFrame = NSRect(x: 0, y: window.frame.height - height, width: window.frame.width, height: height)
        if container.frame != containerFrame { container.frame = containerFrame }
        if titlebar.frame != container.bounds { titlebar.frame = container.bounds }
        // The title bar's own blur (a view with a backdrop layer) would sit over the header and soften it.
        for view in titlebar.subviews where !view.isHidden {
            if let layer = view.layer, String(describing: type(of: layer)).contains("Backdrop") { view.isHidden = true }
        }
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, type) in buttons.enumerated() {
            guard let button = window.standardWindowButton(type) else { continue }
            let centre = NSPoint(x: lights.inset + TrafficLights.size / 2 + CGFloat(index) * (TrafficLights.size + TrafficLights.gap),
                                 y: height / 2)
            let origin = NSPoint(x: (centre.x - button.frame.width / 2).rounded(), y: (centre.y - button.frame.height / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }
}

/// A window's content view that calls `onLayout` after each layout, so the traffic lights stay in place.
/// No safe area: the content draws its own header under the transparent title bar, from the window's top
/// edge (with the title bar's safe area SwiftUI would push it down by the title bar's height).
final class ChromeHostingView<Content: View>: NSHostingView<Content> {
    var onLayout: (() -> Void)?

    required init(rootView: Content) {
        super.init(rootView: rootView)
        safeAreaRegions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Behind a header: the empty parts move the window, and a double click zooms or minimises it as the
/// system setting says (Desktop & Dock › Double-click a window's title bar), like the title bar it replaces.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}
