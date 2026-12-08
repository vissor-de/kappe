// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeAI
import KappeCore
import SwiftUI

// Reference: design/screens/Settings-claude-light.png, Settings-claude-dark.png
struct ClaudeSettingsTab: View {
    @Environment(Settings.self) private var settings
    @State private var connector = ClaudeConnector.shared

    var body: some View {
        @Bindable var settings = settings
        @Bindable var connector = connector
        SettingsPage {
            HeroCard(
                title: "Kappe connector for Claude",
                message: "Lets Claude Code and the Claude app read your captures. Runs on this Mac and only reads.",
                titleGap: 3
            ) {
                // Settings-claude: the Kappe symbol (30 pt) on a 48 pt Ink tile, the same in light and dark.
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(Color(.sRGB, red: 11 / 255, green: 11 / 255, blue: 11 / 255))
                    .frame(width: Theme.Space.s48, height: Theme.Space.s48)
                    .overlay { Image("Symbol").resizable().frame(width: 30, height: 30) }
                    .accessibilityHidden(true)
            }

            SettingsSection("Connect") {
                SettingsRow("Claude Code", subtitle: "claude mcp add kappe") {
                    ConnectionControls(status: connector.codeStatus, busy: connector.codeBusy,
                                       connect: { connector.connectCode() }, remove: { connector.removeCode() })
                }
                SettingsDivider()
                SettingsRow("Claude app", subtitle: "Adds Kappe to the Claude app's connectors after you confirm.") {
                    ConnectionControls(status: connector.appStatus, busy: false,
                                       connect: { connector.pendingAppChange = .add },
                                       remove: { connector.pendingAppChange = .remove })
                }
            }

            SettingsSection("What Claude can read") {
                SettingsToggleRow("Recent captures", isOn: $settings.claudeReadsRecent)
                SettingsDivider()
                SettingsToggleRow("Search by text in captures", isOn: $settings.claudeReadsTextSearch)
                SettingsDivider()
                SettingsToggleRow("Starred captures", isOn: $settings.claudeReadsStarred)
            }

            SettingsSection("Copy for AI", subtitle: "Long edge of the copied image. 1568 px is what Claude reads at full detail.") {
                SettingsRow("Maximum size") {
                    SegmentedPicker(
                        options: Settings.copyForAIMaxSizeOptions.map { ($0, "\($0)") },
                        selection: $settings.copyForAIMaxSize
                    )
                }
            }
        }
        .onAppear { connector.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in connector.refresh() }
        .sheet(item: $connector.pendingAppChange) { change in
            ClaudeAppSheet(change: change, connector: connector)
        }
        .alert(connector.notice?.title ?? "", isPresented: Binding(get: { connector.notice != nil },
                                                                  set: { if !$0 { connector.notice = nil } })) {
            Button("OK") { connector.notice = nil }
        } message: {
            Text(connector.notice?.message ?? "")
        }
    }

}

/// Right side of a Connect row: Connect (primary, plug icon); when connected the green dot, "Connected" and
/// Remove (Settings-claude-light.png); when it points at another copy of Kappe, Update and Remove.
private struct ConnectionControls: View {
    let status: ClaudeSetup.Status
    let busy: Bool
    let connect: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            switch status {
            case .notConnected:
                Button(action: connect) { IconLabel(title: "Connect", icon: "plug-connected") }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
            case .connected:
                HStack(spacing: 6) {
                    StatusDot(color: Theme.statusOK)
                    Text("Connected").font(.geist(.medium, 12)).foregroundStyle(Theme.ink)
                }
                Button("Remove", action: remove)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(busy)
            case let .stale(path):
                Text("Another copy of Kappe")
                    .font(.geist(.medium, 12))
                    .foregroundStyle(Theme.ink2)
                    .help(path)
                Button("Remove", action: remove)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(busy)
                Button("Update", action: connect)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                    .help("Point it at this copy of Kappe")
            }
        }
    }
}

/// Shows exactly what changes in the Claude app's settings file, with Add / Remove and Cancel.
private struct ClaudeAppSheet: View {
    let change: ClaudeConnector.AppChange
    let connector: ClaudeConnector

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            Text(change == .add ? "Add Kappe to the Claude app" : "Remove Kappe from the Claude app")
                .font(.geist(.semibold, 15))
                .foregroundStyle(Theme.ink)
            Text(change == .add
                 ? "Kappe will add this entry to \"mcpServers\" in the Claude app's settings file. Everything else in the file stays as it is, and a backup is saved next to it."
                 : "Kappe will remove this entry from \"mcpServers\" in the Claude app's settings file. Everything else stays as it is, and a backup is saved next to it.")
                .textStyle(.body)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Text(change == .add ? ClaudeDesktopConfig.entryJSON(executable: connector.executable)
                                : "\"kappe\": " + (ClaudeDesktopConfig.configuredCommand(at: connector.desktopConfig)
                                    .map { "{ \"command\": \"\($0)\" }" } ?? "{ }"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .padding(Theme.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.s1))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            Text(connector.desktopConfig.path)
                .font(.geist(.regular, 11))
                .foregroundStyle(Theme.ink2)
                .textSelection(.enabled)
            HStack(spacing: Theme.Space.s8) {
                Spacer()
                Button("Cancel") { connector.pendingAppChange = nil }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(change == .add ? "Add" : "Remove") { connector.applyAppChange(change) }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.s24)
        .frame(width: 460)
        .background(Theme.win)
    }
}
