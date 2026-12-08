// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import SwiftUI

// Reference: design/screens/Settings-library-light.png, Settings-library-dark.png
struct LibrarySettingsTab: View {
    @Environment(Settings.self) private var settings
    @Environment(\.captureStore) private var captureStore
    @State private var storage: String = "Counting…"
    /// The folder picked in "Change" while the Move / Keep sheet is up.
    @State private var pendingFolder: PendingFolder?

    var body: some View {
        @Bindable var settings = settings
        SettingsPage {
            SettingsSection("Save location") {
                SettingsRow("Folder", subtitle: displayPath(settings.saveFolder)) {
                    Button("Change", action: chooseFolder)
                        .buttonStyle(SecondaryButtonStyle())
                }
                .help(settings.saveFolder.path)
                SettingsDivider()
                SettingsRow("File name", subtitle: exampleFileName) {
                    SegmentedPicker(
                        options: [(ImageFormat.png, "PNG"), (.jpeg, "JPEG")],
                        selection: $settings.fileFormat
                    )
                }
                if let error = settings.saveFolderError {
                    SettingsDivider()
                    SettingsRow("Could not use this folder", subtitle: error)
                }
            }

            SettingsSection("Cleanup", subtitle: "Moved to the Trash, never deleted. Starred captures are always kept.") {
                SettingsToggleRow("Clean up unstarred captures", isOn: $settings.cleanupEnabled)
                SettingsDivider()
                SettingsRow("After") {
                    SegmentedPicker(
                        options: Settings.cleanupDayOptions.map { ($0, "\($0) days") },
                        selection: $settings.cleanupAfterDays
                    )
                    .disabled(!settings.cleanupEnabled)
                }
            }

            SettingsSection("Text search") {
                SettingsToggleRow(
                    "Recognise text in captures",
                    subtitle: "Runs on this Mac, so you can search by what a capture says.",
                    isOn: $settings.recognizeText
                )
            }

            SettingsSection("Storage") {
                SettingsRow(storage) {
                    Button {
                        if !NSWorkspace.shared.open(settings.saveFolder) {
                            CaptureCoordinator.log.error("Show in Finder: cannot open \(settings.saveFolder.path, privacy: .private)")
                            CaptureToast.shared.problem("Couldn’t open the folder", detail: "It may be on a disk that isn’t connected.")
                        }
                    } label: {
                        IconLabel(title: "Show in Finder", icon: "folder-open")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .task(id: settings.saveFolder) { await loadStorage() }
        .sheet(item: $pendingFolder) { pending in
            MoveCapturesSheet(pending: pending, from: settings.saveFolder) { pendingFolder = nil }
        }
    }

    private var exampleFileName: String {
        FileStore(folder: settings.saveFolder).baseName(for: Date()) + "." + settings.fileFormat.fileExtension
    }

    private func displayPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func loadStorage() async {
        let usage = await LibraryStorage.load(folder: settings.saveFolder, store: captureStore)
        storage = "\(LibraryStorage.countText(usage.count)), \(LibraryStorage.sizeText(usage.bytes))"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Save Location"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.saveFolder
        WindowPresenter.activateForModal()
        guard panel.runModal() == .OK, let url = panel.url,
              Capture.rootPath(url) != Capture.rootPath(settings.saveFolder) else { return }
        // Changing the folder never marks captures deleted: with captures in the old folder,
        // ask whether to move them or keep them where they are.
        Task {
            let count = await LibraryServices.shared.capturesInSaveFolder()
            if count > 0 {
                pendingFolder = PendingFolder(url: url, count: count)
            } else {
                await LibraryServices.shared.changeSaveFolder(to: url, move: false)
            }
        }
    }
}

struct PendingFolder: Identifiable {
    let url: URL
    let count: Int
    var id: String { url.path }
}

/// "Move your captures to the new folder?" Move (default) or Keep where they are.
/// Not in the designs: built from the Settings components (headline, Ink 2 body, primary and
/// secondary buttons, the onboarding status line style for progress).
struct MoveCapturesSheet: View {
    let pending: PendingFolder
    let from: URL
    let done: () -> Void
    @State private var progress: (done: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                Text("Move your captures to the new folder?")
                    .textStyle(.headline)
                    .foregroundStyle(Theme.ink)
                Text(message)
                    .textStyle(.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress {
                HStack(spacing: Theme.Space.s8) {
                    StatusDot(color: Theme.statusWaiting)
                    Text("Moving \(progress.done) of \(progress.total)…")
                        .textStyle(.body)
                        .foregroundStyle(Theme.ink2)
                        .monospacedDigit()
                }
            }
            HStack(spacing: Theme.Space.s8) {
                Spacer()
                Button("Keep where they are") { run(move: false) }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Move") { run(move: true) }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(progress != nil)
        }
        .padding(Theme.Space.s24)
        .frame(width: 440)
        .background(Theme.bg)
    }

    private var message: String {
        let count = pending.count == 1 ? "1 capture is" : "\(pending.count) captures are"
        return "\(count) in \(Self.display(from)). Move them into \(Self.display(pending.url)), keeping their year and month folders, or keep them where they are. Kappe shows them either way."
    }

    private static func display(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func run(move: Bool) {
        if move { progress = (0, pending.count) }
        Task {
            await LibraryServices.shared.changeSaveFolder(to: pending.url, move: move) { done, total in
                Task { @MainActor in progress = (done, total) }
            }
            done()
        }
    }
}

extension EnvironmentValues {
    /// The capture index, if it opened at launch.
    @Entry var captureStore: CaptureStore?
}
