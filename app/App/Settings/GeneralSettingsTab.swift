// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCore
import SwiftUI

// Reference: design/screens/Settings-general-light.png, Settings-general-dark.png
struct GeneralSettingsTab: View {
    @Environment(Settings.self) private var settings
    @State private var launchAtLogin = LaunchAtLogin()

    var body: some View {
        @Bindable var settings = settings
        SettingsPage {
            SettingsSection("Startup") {
                SettingsToggleRow(
                    "Launch at login",
                    subtitle: launchAtLoginNote,
                    isOn: Binding(get: { launchAtLogin.isEnabled }, set: { launchAtLogin.set($0) })
                )
                SettingsDivider()
                SettingsToggleRow("Show Kappe in the menu bar", isOn: $settings.showInMenuBar)
            }

            SettingsSection("After capture", subtitle: "Where every capture goes the moment you take it.") {
                SettingsToggleRow("Copy to clipboard", isOn: $settings.copyToClipboard)
                SettingsDivider()
                SettingsToggleRow("Show on the Shelf", isOn: $settings.showOnShelf)
                SettingsDivider()
                SettingsToggleRow("Hide the Shelf automatically", subtitle: "After 6 seconds. Your captures stay on it.",
                                  isOn: $settings.shelfAutoHide)
                    .disabled(!settings.showOnShelf)
                SettingsDivider()
                SettingsRow("Shelf position") {
                    SegmentedPicker(
                        options: [(ShelfPosition.left, "Left"), (.right, "Right")],
                        selection: $settings.shelfPosition
                    )
                }
                SettingsDivider()
                SettingsToggleRow("Play a sound", isOn: $settings.playSound)
            }

            SettingsSection("Appearance") {
                SettingsRow("Theme") {
                    SegmentedPicker(
                        options: [(AppTheme.system, "System"), (.light, "Light"), (.dark, "Dark")],
                        selection: $settings.theme
                    )
                }
            }

            Button("Show welcome again") {
                OnboardingWindowController.shared.show(page: 0)
            }
            .buttonStyle(PlainLinkButtonStyle())
            .padding(.horizontal, -Theme.Space.s4)
        }
        .onAppear { launchAtLogin.refresh() }
        .onChange(of: settings.theme) { _, theme in Appearance.apply(theme) }
    }

    private var launchAtLoginNote: String? {
        if let error = launchAtLogin.errorMessage { return error }
        if launchAtLogin.needsApproval { return "Allow Kappe in System Settings › General › Login Items." }
        return nil
    }
}
