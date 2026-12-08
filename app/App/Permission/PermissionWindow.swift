// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import SwiftUI

/// Banner from design/screens/Permission-light.png / -dark.png: shown at the top of the Library while
/// Screen Recording access is missing, and in its own small window while the Library is closed.
struct PermissionBanner: View {
    @State private var permission = ScreenCapturePermission.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        HStack(spacing: 14) {
            Icon("alert-triangle", size: 20)
                .foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 2) {
                Text("Kappe can’t take screenshots right now")
                    .font(.geist(.semibold, 13))
                    .foregroundStyle(Theme.ink)
                Text(permission.mayNeedRelaunch
                     ? "If you already allowed Kappe, macOS needs Kappe to relaunch before it applies."
                     : "macOS turned off Screen Recording for Kappe. Your Library is safe, only new captures are paused.")
                    .font(.geist(.regular, 12))
                    .lineSpacing(Theme.lineSpacing(17, size: 12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if permission.mayNeedRelaunch {
                Button("Relaunch Kappe") { permission.relaunch(resumeOnboardingPage: nil) }
                    .buttonStyle(LibraryButtonStyle())
                    .fixedSize()
            } else {
                Button {
                    permission.requestAndOpenSettings()
                } label: {
                    LibraryLabel(title: "Open System Settings", icon: "external-link")
                }
                .buttonStyle(LibraryButtonStyle())
                .fixedSize()
            }
        }
        .padding(.vertical, 14)
        .padding(.leading, Theme.Space.s16)
        .padding(.trailing, 14)
        .background(shape.fill(Theme.s1))
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
        .pollsScreenCapturePermission()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isStaticText)
    }
}

struct PermissionWindowContent: View {
    var body: some View {
        PermissionBanner()
            .padding(.top, PermissionWindowController.titlebarHeight)
            .padding([.horizontal, .bottom], Theme.Space.s24)
            .frame(width: PermissionWindowController.width)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.win)
    }
}

/// Shows the banner when onboarding is done but Screen Recording access is missing,
/// and closes it as soon as access returns.
@MainActor
final class PermissionWindowController {
    static let shared = PermissionWindowController()
    static let width: CGFloat = 760          // design/tokens.json window.settings.w
    /// Room for the traffic lights above the banner (app only: the design shows the banner in the Library).
    static let titlebarHeight: CGFloat = 52
    static let trafficLights = WindowChrome.TrafficLights(inset: 20, centreY: titlebarHeight / 2)

    private var window: NSWindow?
    private var observation: Task<Void, Never>?

    func checkAndShowIfNeeded() {
        let permission = ScreenCapturePermission.shared
        permission.refresh()
        guard Settings.shared.onboardingCompleted, !permission.isGranted else { return }
        // The Library shows the banner itself.
        guard !LibraryWindowController.shared.isVisible else { return }
        show()
    }

    /// A capture found Screen Recording access missing: show the window even before onboarding is done.
    func showForCapture() {
        ScreenCapturePermission.shared.refresh()
        if LibraryWindowController.shared.isVisible {
            LibraryWindowController.shared.show()
            return
        }
        show()
    }

    private func show() {
        if let window {
            WindowPresenter.bringToFront(window, center: false)
            return
        }
        let content = PermissionWindowContent()
        let size = NSHostingView(rootView: content).fittingSize
        let window = KappeWindow.make(id: "permission", title: "Screen Recording", size: size,
                                      miniaturizable: true, lights: Self.trafficLights, rootView: content)
        self.window = window
        WindowPresenter.bringToFront(window, center: true)
        observeGrant()
    }

    private func observeGrant() {
        observation?.cancel()
        observation = Task { [weak self] in
            while !Task.isCancelled {
                if ScreenCapturePermission.shared.isGranted {
                    self?.close()
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func close() {
        observation?.cancel()
        observation = nil
        window?.close()
        window = nil
    }
}
