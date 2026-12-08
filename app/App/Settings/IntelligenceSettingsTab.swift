// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCore
import KappeIntelligence
import SwiftUI

// Reference: design/screens/Settings-intelligence-ready-*.png and Settings-intelligence-waiting-*.png
struct IntelligenceSettingsTab: View {
    @Environment(Settings.self) private var settings
    private let service = IntelligenceService.shared

    private var status: IntelligenceStatus { IntelligenceStatus(service.availability) }

    var body: some View {
        @Bindable var settings = settings
        SettingsPage {
            HeroCard(title: status.title, titleDot: status.dot, message: status.message) {
                iconTile
            } trailing: {
                if status.offersSystemSettings {
                    Button {
                        SystemSettingsLink.open(SystemSettingsLink.appleIntelligence)
                    } label: {
                        IconLabel(title: "Open System Settings", icon: "external-link")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }

            SettingsSection("Features", subtitle: "Needs a Mac with M1 or later, macOS 27 and Apple Intelligence turned on.") {
                feature("Automatic names", "Every capture gets a real title, used in the file name.", $settings.automaticNames)
                SettingsDivider()
                feature("Ask your library", "Search your captures in plain words.", $settings.askYourLibrary)
                SettingsDivider()
                feature("Smarter redaction", "Also finds names, addresses and customer data.", $settings.smarterRedaction)
                SettingsDivider()
                // Vision, not Apple Intelligence: usable on every supported Mac.
                SettingsToggleRow(
                    "Click to cut out",
                    subtitle: status.isReady
                        ? "Isolate any element on a transparent background."
                        : "Isolate any element on a transparent background. Works on this Mac.",
                    isOn: $settings.clickToCutOut
                )
                SettingsDivider()
                feature("Copy with description", "Copies the image with a short description.", $settings.copyWithDescription)
            }
        }
        .onAppear { service.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in service.refresh() }
    }

    /// While Apple Intelligence is not available the toggles show off and cannot be changed (all but
    /// Click to cut out, which runs on Vision);
    /// the stored choice is kept for when it becomes available.
    private func feature(_ title: String, _ subtitle: String, _ binding: Binding<Bool>) -> some View {
        SettingsToggleRow(
            title,
            subtitle: subtitle,
            isOn: status.isReady ? binding : .constant(false)
        )
        .disabled(!status.isReady)
    }

    private var iconTile: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return Icon("sparkles", size: 24)
            .foregroundStyle(Theme.ink)
            .frame(width: Theme.Space.s48, height: Theme.Space.s48)
            .background(shape.fill(Theme.win))
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// Whether the on-device model can be used, in plain words for the hero card.
enum IntelligenceStatus: Equatable {
    case ready
    case turnedOff          // Apple silicon, Apple Intelligence off
    case preparing          // model still downloading
    case notEligible        // this Mac cannot run it
    case needsNewerMacOS    // older than macOS 27

    /// The state IntelligenceService publishes, in the hero card's terms.
    init(_ availability: IntelligenceAvailability) {
        self = switch availability {
        case .available: .ready
        case .notEnabled: .turnedOff
        case .modelNotReady: .preparing
        case .deviceNotEligible: .notEligible
        case .osTooOld: .needsNewerMacOS
        }
    }

    var isReady: Bool { self == .ready }
    var offersSystemSettings: Bool { self == .turnedOff }

    var title: String {
        switch self {
        case .ready: "Ready on this Mac"
        case .notEligible: "Not available on this Mac"
        case .turnedOff, .preparing, .needsNewerMacOS: "Turns on by itself"
        }
    }

    var dot: Color? {
        switch self {
        case .ready: Theme.statusOK
        case .turnedOff, .preparing, .needsNewerMacOS: Theme.statusWaiting
        case .notEligible: nil
        }
    }

    var message: String {
        switch self {
        case .ready:
            "Apple Intelligence is on. Everything runs on this Mac, nothing is sent anywhere."
        case .turnedOff:
            "This Mac has Apple silicon, but Apple Intelligence is off. Turn it on in System Settings and Kappe activates these features on its own."
        case .preparing:
            "Apple Intelligence is still getting ready on this Mac. Kappe activates these features on its own when it is done."
        case .needsNewerMacOS:
            "These features need macOS 27. After you update, Kappe activates them on its own."
        case .notEligible:
            "These features need a Mac with M1 or later. Everything else in Kappe works as usual."
        }
    }
}
