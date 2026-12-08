// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import SwiftUI

/// Sidebar: Library and Apps sections, storage card at the bottom (Library-light.png).
struct LibrarySidebar: View {
    @Bindable var model: LibraryModel
    let notes: NotesModel
    @Environment(Settings.self) private var settings
    @State private var usage = LibraryStorage.Usage()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s20) {
            Color.clear.frame(height: WindowChrome.TrafficLights.size)   // the traffic lights' row
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: Theme.Space.s20) {
                    section("Library") {
                        row(.all, title: "All captures", icon: "photo", count: model.counts.all)
                        // Recognised text arrives in Phase 11.
                        SidebarRow(title: "Text", icon: .tabler("file-text"), count: notes.count, selected: model.filter == .text) {
                            if model.askMode { LibraryAskService.leave(model) }
                            model.filter = .text
                        }
                        row(.onShelf, title: "On Shelf", icon: "stack-2", count: model.counts.onShelf)
                        row(.starred, title: "Starred", icon: "star", count: model.counts.starred)
                        if settings.cleanupEnabled {
                            row(.leavingSoon, title: "Leaving soon", icon: "clock", count: model.counts.leavingSoon)
                        }
                    }
                    if !model.apps.isEmpty {
                        section("Apps") {
                            ForEach(model.apps) { app in
                                SidebarRow(title: app.name, icon: .app(app.key.bundleID), count: app.count,
                                           selected: model.filter == .app(app.key)) { model.filter = .app(app.key) }
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            storageCard
        }
        .padding(.top, LibraryStyle.sidebarTopPadding)
        .padding(.horizontal, Theme.Space.s12)
        .padding(.bottom, Theme.Space.s16)
        .frame(maxHeight: .infinity, alignment: .top)
        // The traffic lights' row and the space around it move the window, like a title bar.
        .background(alignment: .top) {
            WindowDragArea().frame(height: LibraryStyle.sidebarTopPadding + WindowChrome.TrafficLights.size + Theme.Space.s20)
        }
        .background(Theme.bg)
        .task(id: StorageKey(count: model.counts.all, folder: settings.saveFolder)) {
            usage = await LibraryStorage.load(folder: settings.saveFolder, store: model.store)
        }
    }

    private struct StorageKey: Hashable {
        let count: Int
        let folder: URL
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text(title)
                .font(.geist(.semibold, 12))
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 10)
                .padding(.bottom, Theme.Space.s4)
            rows()
        }
    }

    private func row(_ filter: LibraryFilter, title: String, icon: String, count: Int) -> some View {
        SidebarRow(title: title, icon: .tabler(icon), count: count, selected: model.filter == filter) { model.filter = filter }
    }

    /// Same numbers as Settings › Library: indexed captures and the save folder's size on disk.
    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.s8) {
                Text(LibraryStorage.countText(usage.count))
                    .font(.geist(.semibold, 13))
                    .foregroundStyle(Theme.ink)
                Rectangle().fill(Theme.line).frame(width: 1, height: 12)
                Text(LibraryStorage.sizeText(usage.bytes))
                    .font(.geist(.medium, 13))
                    .foregroundStyle(Theme.ink2)
            }
            .lineLimit(1)
            HStack(spacing: 5) {
                Icon("clock", size: 11)
                Text(settings.cleanupEnabled ? "Unstarred leave after \(settings.cleanupAfterDays) days" : "Cleanup is off")
                    .font(.geist(.regular, 10.5))
            }
            .foregroundStyle(Theme.ink2)
            .frame(height: 14)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.s1))
    }
}

struct SidebarRow: View {
    enum RowIcon {
        case tabler(String)
        case app(String?)   // bundle id; the app's own icon
    }

    let title: String
    let icon: RowIcon
    let count: Int?
    let selected: Bool
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                iconView
                Text(title)
                    .font(.geist(selected ? .semibold : .regular, 13))
                    .foregroundStyle(enabled ? Theme.ink : Theme.ink3)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let count {
                    Text(count.formatted(.number))
                        .font(.geist(.regular, 12))
                        .foregroundStyle(Theme.ink2)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.Control.rowHeight)
            .background(RoundedRectangle(cornerRadius: LibraryStyle.sidebarRowRadius, style: .continuous)
                .fill(selected ? Theme.s2 : (hovering && enabled ? Theme.hov : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case let .tabler(name):
            Icon(name).foregroundStyle(enabled ? Theme.ink2 : Theme.ink3)
        case let .app(bundleID):
            if let image = AppIcons.icon(for: bundleID) {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 16, height: 16).accessibilityHidden(true)
            } else {
                Icon("app-window").foregroundStyle(Theme.ink2)
            }
        }
    }
}

/// The real app icon for a bundle id (NSWorkspace), cached.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage?] = [:]

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = cache[bundleID] { return cached }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[bundleID] = image
        return image
    }
}
