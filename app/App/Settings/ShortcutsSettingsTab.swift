// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShortcuts
import SwiftUI

// Reference: design/screens/Settings-shortcuts-light.png, Settings-shortcuts-dark.png
// Per decision 10, Kappe never writes com.apple.symbolichotkeys: the user switches the native
// shortcuts off in System Settings, and Kappe only reads whether they are still on.
struct ShortcutsSettingsTab: View {
    @Environment(Settings.self) private var settings
    @State private var recorder = ShortcutRecorderModel()

    var body: some View {
        @Bindable var settings = settings
        SettingsPage {
            SettingsSection("macOS shortcuts") {
                SettingsToggleRow(
                    "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Kappe",
                    subtitle: "Switch off the macOS screenshot shortcuts once, so these keys reach Kappe.",
                    isOn: $settings.useScreenshotKeys
                )
                SettingsDivider()
                if settings.useScreenshotKeys {
                    NativeShortcutStatusLine {
                        openButton
                    }
                    .padding(SettingsMetrics.rowPadding)
                    .frame(maxWidth: .infinity, minHeight: Theme.Control.listRowHeight, alignment: .leading)
                } else {
                    SettingsRow("Keyboard Shortcuts", subtitle: "System Settings › Keyboard › Keyboard Shortcuts › Screenshots") {
                        openButton
                    }
                }
            }

            SettingsSection("Capture") { shortcutRows(KappeShortcut.captureRows) }
            SettingsSection("Tools") { shortcutRows(KappeShortcut.toolRows) }
        }
        .pollsNativeShortcuts()
        .onDisappear { recorder.cancel() }
    }

    private var openButton: some View {
        Button {
            SystemSettingsLink.open(SystemSettingsLink.keyboard)
        } label: {
            IconLabel(title: "Open", icon: "external-link")
        }
        .buttonStyle(SecondaryButtonStyle())
    }

    @ViewBuilder
    private func shortcutRows(_ rows: [KappeShortcut]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element) { index, item in
            if index > 0 { SettingsDivider() }
            ShortcutRow(item: item, recorder: recorder)
        }
    }
}

/// One shortcut row: title, the conflict message in Danger when a recording was refused, and the key cap.
private struct ShortcutRow: View {
    let item: KappeShortcut
    let recorder: ShortcutRecorderModel

    var body: some View {
        HStack(spacing: Theme.Space.s16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .textStyle(.body)
                    .foregroundStyle(Theme.ink)
                if let message = recorder.message(for: item) {
                    Text(message)
                        .font(.custom("Geist-Regular", fixedSize: 12))
                        .foregroundStyle(Theme.danger)
                }
            }
            Spacer(minLength: Theme.Space.s16)
            ShortcutRecorderCap(item: item, recorder: recorder)
        }
        .padding(.horizontal, Theme.Space.s16)
        .padding(.vertical, 10)
        .frame(minHeight: Theme.Control.listRowHeight)
    }
}

// MARK: - Recording

/// Click a key cap, press keys: the shortcut is stored. Escape cancels, Delete clears.
/// A shortcut another Kappe row already uses is refused and shown in the Danger colour.
@MainActor
@Observable
final class ShortcutRecorderModel {
    private(set) var recording: KappeShortcut?
    /// Modifiers held so far while recording, shown live ("⌥⇧⌘").
    private(set) var heldModifiers = ""
    private var failure: (item: KappeShortcut, message: String)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?

    func error(for item: KappeShortcut) -> String? {
        failure?.item == item ? failure?.message : nil
    }

    /// The refused recording, else whether macOS or another app holds the combination (registration failed).
    func message(for item: KappeShortcut) -> String? {
        if let error = error(for: item) { return error }
        guard recording != item, Hotkeys.shared.isUnavailable(item) else { return nil }
        return Hotkeys.unavailableMessage
    }

    func toggle(_ item: KappeShortcut) {
        if recording == item { cancel() } else { start(item) }
    }

    func start(_ item: KappeShortcut) {
        cancel()
        failure = nil
        recording = item
        Hotkeys.shared.pauseAll(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return swallow ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if recording != nil { Hotkeys.shared.pauseAll(false) }
        recording = nil
        heldModifiers = ""
    }

    /// True: the event was used for recording and goes no further.
    private func handle(_ event: NSEvent) -> Bool {
        guard let item = recording else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            // A click on the cap itself toggles through its button; anywhere else ends recording.
            if !(event.window?.contentView?.hitTest(event.locationInWindow).map(isCapView) ?? false) { cancel() }
            return false
        case .flagsChanged:
            heldModifiers = Self.symbols(event.modifierFlags)
            return true
        default:
            break
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch event.keyCode {
        case 53 where modifiers.isEmpty:   // Escape
            cancel()
            return true
        case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty:   // Delete, forward Delete
            Hotkeys.shared.set(nil, for: item)
            cancel()
            return true
        default:
            break
        }
        guard let shortcut = Shortcut(event: event), ShortcutRules.isUsable(shortcut) else {
            NSSound.beep()
            return true
        }
        if SystemShortcuts.isTaken(shortcut) {
            failure = (item, "\(ShortcutRules.display(shortcut)) is used by macOS.")
            NSSound.beep()
            cancel()
            return true
        }
        if let other = Hotkeys.shared.set(shortcut, for: item) {
            failure = (item, "\(ShortcutRules.display(shortcut)) is already used by \(other.title).")
            NSSound.beep()
        }
        cancel()
        return true
    }

    private func isCapView(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let v = current {
            if v.identifier?.rawValue == ShortcutRecorderCap.viewID { return true }
            current = v.superview
        }
        return false
    }

    static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s
    }
}

/// The key cap from the design (28 pt high, 12 pt sides, 7 pt radius, Surface fill, Line border,
/// 13 pt medium, 0.04 em tracking). Recording: Primary border; refused: Danger border.
struct ShortcutRecorderCap: View {
    static let viewID = "pro.kappe.shortcut-cap"
    let item: KappeShortcut
    let recorder: ShortcutRecorderModel
    private let hotkeys = Hotkeys.shared

    var body: some View {
        let isRecording = recorder.recording == item
        let failed = recorder.message(for: item) != nil
        Button { recorder.toggle(item) } label: {
            KeyCap(keys: label(isRecording: isRecording),
                   muted: isRecording || hotkeys.shortcut(item) == nil,
                   border: isRecording ? Theme.acc : failed ? Theme.danger : Theme.line)
        }
        .buttonStyle(.plain)
        .background(CapMarker())
        .help(isRecording ? "Press the new shortcut. Escape cancels, Delete clears." : "Click to record a new shortcut")
        .accessibilityLabel("\(item.title) shortcut")
        .accessibilityValue(hotkeys.shortcut(item).map(ShortcutRules.display) ?? "None")
    }

    private func label(isRecording: Bool) -> String {
        if isRecording { return recorder.heldModifiers.isEmpty ? "Type shortcut" : recorder.heldModifiers }
        return hotkeys.shortcut(item).map(ShortcutRules.display) ?? "Record shortcut"
    }

    /// Tags the cap's AppKit view so a click on it is told apart from a click elsewhere.
    private struct CapMarker: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = NSUserInterfaceItemIdentifier(ShortcutRecorderCap.viewID)
            return view
        }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}
