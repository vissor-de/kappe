// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Titled window whose SwiftUI content runs under a transparent titlebar, so the content
/// draws its own header (designs show traffic lights only, no system title). The title bar is
/// WindowChrome's: no toolbar (its glass bar would cover the content), the traffic lights at `lights`.
@MainActor
enum KappeWindow {
    static func make(id: String, title: String, size: NSSize, miniaturizable: Bool = false,
                     lights: WindowChrome.TrafficLights, rootView: some View) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if miniaturizable { style.insert(.miniaturizable) }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.title = title
        WindowChrome.configure(window)
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenNone)
        window.standardWindowButton(.zoomButton)?.isEnabled = false

        // The title bar's band (the traffic lights' row) moves the window, and a double click does what the
        // system setting says; the rest of the background moves it too (isMovableByWindowBackground).
        let host = ChromeHostingView(rootView: rootView.background(alignment: .top) {
            WindowDragArea().frame(height: 2 * lights.centreY)
        })
        host.sizingOptions = []
        host.onLayout = { [weak window] in
            guard let window else { return }
            WindowChrome.place(lights, in: window)
        }
        // Exactly `size` (see WindowChrome.install); Settings then sizes itself to its tab.
        WindowChrome.install(host, in: window, size: size)
        WindowChrome.place(lights, in: window)
        return window
    }
}

/// App icon at a given visual body size. The icon image includes macOS's transparent margin
/// (body 824 of 1024, design/tokens.md), so the image is drawn larger than the body.
struct AppIconImage: View {
    let bodySize: CGFloat

    var body: some View {
        let size = bodySize * 1024 / 824
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .frame(width: bodySize, height: bodySize)
            .accessibilityHidden(true)
    }
}
