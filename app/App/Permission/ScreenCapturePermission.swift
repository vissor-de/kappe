// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import KappeCore
import Observation
import SwiftUI

/// Screen Recording permission (macOS calls it "Screen & System Audio Recording").
@MainActor
@Observable
final class ScreenCapturePermission {
    static let shared = ScreenCapturePermission()

    /// Privacy & Security › Screen Recording.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    private static let requestedKey = "permission.screenCaptureRequested"

    private(set) var isGranted = CGPreflightScreenCaptureAccess()

    /// True once the user went to System Settings and came back while access still reads as missing.
    /// macOS sometimes applies a new Screen Recording grant only after the app relaunches.
    private(set) var mayNeedRelaunch = false

    @ObservationIgnored private var sentToSettings = false

    func refresh() {
        let granted = CGPreflightScreenCaptureAccess()
        if granted != isGranted { isGranted = granted }
        if granted { mayNeedRelaunch = false }
    }

    /// First time: CGRequestScreenCaptureAccess() (adds Kappe to the list and shows the system prompt).
    /// Every time: opens Privacy & Security › Screen Recording.
    func requestAndOpenSettings() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.requestedKey) {
            defaults.set(true, forKey: Self.requestedKey)
            _ = CGRequestScreenCaptureAccess()
        }
        sentToSettings = true
        NSWorkspace.shared.open(Self.settingsURL)
    }

    /// Called when Kappe becomes the active app again.
    func appDidBecomeActive() {
        refresh()
        if sentToSettings && !isGranted { mayNeedRelaunch = true }
    }

    /// Quits Kappe and starts it again once this process has exited.
    /// `resumeOnboardingPage` reopens onboarding on that page (0-based) after the relaunch.
    func relaunch(resumeOnboardingPage: Int?) {
        if let page = resumeOnboardingPage { Settings.shared.setOnboardingResumePage(page) }
        let pid = ProcessInfo.processInfo.processIdentifier
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$0\"", path]
        do {
            try task.run()
        } catch {
            AppServices.log.error("Relaunch failed: \(error.logSummary, privacy: .public)")
            return
        }
        NSApp.terminate(nil)
    }
}

extension View {
    /// Re-checks the permission every second while this view is on screen.
    func pollsScreenCapturePermission() -> some View {
        task {
            while !Task.isCancelled {
                ScreenCapturePermission.shared.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}