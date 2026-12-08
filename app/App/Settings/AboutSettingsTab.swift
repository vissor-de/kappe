// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

// Reference: design/screens/Settings-about-light.png, Settings-about-dark.png
struct AboutSettingsTab: View {
    @State private var showsAcknowledgements = false

    var body: some View {
        SettingsPage {
            // Settings-about: one column, 14 pt between icon, title, version, text and buttons;
            // 8 pt above, 4 pt below; the text 13 / 19, at most 420 wide.
            VStack(spacing: 14) {
                AppIconImage(bodySize: 96)
                Text("Kappe")
                    .textStyle(.title)
                    .foregroundStyle(Theme.ink)
                Text(versionText)
                    .textStyle(.body)
                    .foregroundStyle(Theme.ink2)
                    .textSelection(.enabled)
                Text("Free and open source under GPL-3.0-or-later. Published by Vissor. No account, no analytics. The only network request is the update check.")
                    .font(.custom("Geist-Regular", fixedSize: 13))
                    .lineSpacing(Theme.lineSpacing(19, size: 13))
                    .foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.s8) {
                    Button("Check for updates") {
                        AppUpdater.shared.checkForUpdates()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Button {
                        NSWorkspace.shared.open(Links.github)
                    } label: {
                        IconLabel(title: "Source on GitHub", icon: "external-link")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Button("kappe.pro") {
                        NSWorkspace.shared.open(Links.website)
                    }
                    .buttonStyle(PlainLinkButtonStyle())
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Theme.Space.s8)
            .padding(.bottom, Theme.Space.s4)

            SettingsCard {
                Button {
                    showsAcknowledgements = true
                } label: {
                    SettingsRow("Acknowledgements", subtitle: "Open-source parts in Kappe") {
                        Icon("chevron-right").foregroundStyle(Theme.ink3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the open-source licences")
            }
        }
        .sheet(isPresented: $showsAcknowledgements) {
            AcknowledgementsSheet()
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        return "Version \(version)"
    }
}

enum Links {
    static let github = URL(string: "https://github.com/vissor-de/kappe")!
    static let website = URL(string: "https://kappe.pro")!
}

/// One open-source project in Kappe and its licence file.
struct License: Identifiable, Hashable {
    let name: String
    /// The licence type shown after the name.
    let kind: String
    /// File name in Contents/Resources/Licenses, without .txt
    let file: String
    var id: String { file }

    static let all: [License] = [
        License(name: "GRDB", kind: "MIT", file: "GRDB-MIT"),
        License(name: "Sparkle", kind: "MIT and others", file: "Sparkle-LICENSE"),
        License(name: "Geist", kind: "SIL Open Font License 1.1", file: "Geist-OFL"),
        License(name: "Tabler Icons", kind: "MIT", file: "Tabler-MIT"),
    ]

    var text: String {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt", subdirectory: "Licenses"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "The licence file is missing from this build."
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Every project's licence in full, in one scroll area; Done stays at the bottom.
struct AcknowledgementsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s24) {
                    VStack(alignment: .leading, spacing: Theme.Space.s8) {
                        Text("Acknowledgements")
                            .textStyle(.headline)
                            .foregroundStyle(Theme.ink)
                        Text("Kappe is built with these open-source projects. Thank you.")
                            .textStyle(.body)
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(License.all) { license in
                        VStack(alignment: .leading, spacing: Theme.Space.s8) {
                            (Text(license.name).foregroundStyle(Theme.ink)
                                + Text("  \(license.kind)").foregroundStyle(Theme.ink2))
                                .font(.custom("Geist-Medium", fixedSize: 13))
                                .accessibilityAddTraits(.isHeader)
                            Text(license.text)
                                .font(.custom("Geist-Regular", fixedSize: 12))
                                .lineSpacing(Theme.lineSpacing(18, size: 12))
                                .foregroundStyle(Theme.ink)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(Theme.Space.s24)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, Theme.Space.s24)
            .padding(.vertical, Theme.Space.s16)
        }
        .frame(width: 560, height: 520)
        .background(Theme.bg)
    }
}
