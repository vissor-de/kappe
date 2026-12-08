// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShortcuts
import Observation
import SwiftUI

/// Global shortcuts (KappeShortcuts) wired to their actions, and the read-only status of macOS's own
/// ⇧⌘3/4/5. Decision 10: Kappe never writes com.apple.symbolichotkeys.
@MainActor
enum ShortcutServices {
    static func start() {
        let capture = CaptureCoordinator.shared
        Hotkeys.shared.install(useScreenshotKeys: Settings.shared.useScreenshotKeys, handlers: [
            .region: { capture.startRegionCapture(viaHotkey: true) },
            .window: { capture.startWindowCapture(viaHotkey: true) },
            .fullScreen: { capture.startScreenCapture(viaHotkey: true) },
            .scrolling: { capture.startScrollingCapture(viaHotkey: true) },
            .captureOverlay: { capture.startOverlay(viaHotkey: true) },
            .repeatLastRegion: { capture.repeatLastRegion(viaHotkey: true) },
            .pickColour: { capture.startColourPicker(viaHotkey: true) },
            .measure: { capture.startMeasure(viaHotkey: true) },
            .grabText: { capture.startGrabText(viaHotkey: true) },
            .pinLastCapture: { PinController.shared.pinLatest() },
        ])
        observeToggle()
        NativeShortcutStatus.shared.refresh()
    }

    private static func observeToggle() {
        withObservationTracking {
            _ = Settings.shared.useScreenshotKeys
        } onChange: {
            Task { @MainActor in
                Hotkeys.shared.setUseScreenshotKeys(Settings.shared.useScreenshotKeys)
                observeToggle()
            }
        }
    }
}

/// Whether macOS still uses ⇧⌘3, ⇧⌘4 or ⇧⌘5. Checked when Kappe becomes active and every 2 s
/// while the Shortcuts tab or onboarding page 3 is on screen (`pollsNativeShortcuts()`).
@MainActor
@Observable
final class NativeShortcutStatus {
    static let shared = NativeShortcutStatus()
    private(set) var nativeStillOn = true

    func refresh() {
        let on = NativeScreenshotShortcuts.nativeStillOn()
        if on != nativeStillOn { nativeStillOn = on }
    }
}

extension View {
    func pollsNativeShortcuts() -> some View {
        task {
            while !Task.isCancelled {
                NativeShortcutStatus.shared.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Status line for the Shortcuts tab and onboarding page 3. Shown only while the Kappe toggle is on:
/// orange with the Open button while macOS still owns the keys, green (status.ok) once they are off.
struct NativeShortcutStatusLine<Button: View>: View {
    @Environment(Settings.self) private var settings
    let status = NativeShortcutStatus.shared
    @ViewBuilder var openButton: Button

    var body: some View {
        if settings.useScreenshotKeys {
            HStack(alignment: .center, spacing: Theme.Space.s8) {
                StatusDot(color: status.nativeStillOn ? Theme.statusWaiting : Theme.statusOK)
                Text(status.nativeStillOn
                     ? "macOS still uses ⇧⌘3, ⇧⌘4 and ⇧⌘5. Switch them off in Keyboard Shortcuts › Screenshots."
                     : "⇧⌘3, ⇧⌘4 and ⇧⌘5 open Kappe.")
                    .textStyle(.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if status.nativeStillOn {
                    Spacer(minLength: Theme.Space.s8)
                    openButton
                }
            }
        }
    }
}
