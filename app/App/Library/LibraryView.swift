// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import KappeShortcuts
import SwiftUI

// Reference: design/screens/Library-light.png, Library-dark.png (and -list, -empty, -search, Permission-*).
struct LibraryView: View {
    @Bindable var model: LibraryModel
    let controller: LibraryWindowController

    private var showsDetail: Bool { !isText && model.detailOpen && model.focused != nil && model.counts.all > 0 }
    private var isText: Bool { model.filter == .text && !model.askMode }

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebar(model: model, notes: controller.notes)
                .frame(width: LibraryStyle.sidebarWidth - 1)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                LibraryHeader(model: model, notes: controller.notes)
                    .frame(height: LibraryStyle.headerHeight - 1)
                    .background(WindowDragArea())   // the header is the title bar here
                Rectangle().fill(Theme.line).frame(height: 1)
                if isText {
                    LibraryTextView(notes: controller.notes, library: model, controller: controller)
                } else {
                    LibraryContent(model: model, controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.win)
            if showsDetail, let capture = model.focused {
                Rectangle().fill(Theme.line).frame(width: 1)
                LibraryDetail(model: model, controller: controller, capture: capture)
                    .frame(width: LibraryStyle.detailWidth - 1)
                    .background(Theme.win)
            }
        }
        .ignoresSafeArea()
        .onChange(of: model.selection) { controller.selectionChanged() }
        .onChange(of: model.filter) { old, new in controller.filterChanged(from: old, to: new) }
        .onChange(of: Settings.shared.cleanupEnabled) { _, enabled in
            if !enabled, model.filter == .leavingSoon { model.filter = .all }
            controller.refreshClock()
        }
        .onChange(of: Settings.shared.cleanupAfterDays) { controller.refreshClock() }
        // Ask is hidden, not disabled, while Apple Intelligence or the Ask switch is off.
        .onChange(of: LibraryAskService.isAvailable) { _, available in
            if !available, model.askMode { LibraryAskService.leave(model) }
        }
    }
}

/// Header title for the current sidebar filter.
extension LibraryFilter {
    var title: String {
        switch self {
        case .all: "All captures"
        case .starred: "Starred"
        case .onShelf: "On Shelf"
        case .leavingSoon: "Leaving soon"
        case .text: "Text"
        case let .app(key): key.name
        }
    }
}

// MARK: - Header

struct LibraryHeader: View {
    @Bindable var model: LibraryModel
    @Bindable var notes: NotesModel
    @FocusState private var searchFocused: Bool
    @FocusState private var askFocused: Bool

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            Text(model.askMode ? "Ask" : model.filter.title)
                .font(.geist(.semibold, 15))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            if model.askMode {
                askField   // Ask-light.png: no view switch
            } else {
                searchField
                viewSwitch
            }
            Button { CaptureCoordinator.shared.startRegionCapture() } label: {
                LibraryLabel(title: "Capture", icon: "camera")
            }
            .buttonStyle(LibraryButtonStyle())
            .fixedSize()
        }
        .padding(.leading, Theme.Space.s24)
        .padding(.trailing, Theme.Space.s20)
        .onChange(of: model.searchFocusRequests) {
            if model.askMode { askFocused = true } else { searchFocused = true }
        }
        .onChange(of: model.askMode) { _, asking in
            if asking { askFocused = true } else { searchFocused = true }
        }
    }

    /// Ask-light.png: 420 pt, sparkles in Ink instead of the magnifier, the focused look of the search field.
    private var askField: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        return HStack(spacing: Theme.Space.s8) {
            Icon("sparkles")
                .foregroundStyle(Theme.ink)
            TextField("", text: $model.askQuestion, prompt: Text("Ask your library").foregroundStyle(Theme.ink2))
                .textFieldStyle(.plain)
                .font(.geist(.regular, 13))
                .foregroundStyle(Theme.ink)
                .focused($askFocused)
                .onSubmit { LibraryAskService.ask(model) }
                .onExitCommand { LibraryAskService.clear(model) }
                .accessibilityLabel("Ask your library")
            Button { LibraryAskService.clear(model) } label: { Icon("x", size: 14) }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink2)
                .help(model.askQuestion.isEmpty && model.ask == nil ? "Back to search" : "Clear")
                .accessibilityLabel(model.askQuestion.isEmpty && model.ask == nil ? "Back to search" : "Clear question")
        }
        .padding(.horizontal, 10 + (askFocused ? 1.5 : 1))   // 10 pt inside the border (box-sizing: border-box)
        .frame(minWidth: LibraryStyle.searchMinWidth, maxWidth: LibraryStyle.askWidth)
        .frame(height: Theme.Control.height)
        .background(shape.fill(askFocused ? Theme.win : Theme.s1))
        .overlay(shape.strokeBorder(askFocused ? Theme.ink : Theme.line, lineWidth: askFocused ? 1.5 : 1))
        .contentShape(shape)
        .onTapGesture { askFocused = true }
    }

    /// The Text view (Text-light.png) searches notes: "Search text".
    private var isText: Bool { model.filter == .text }

    /// Library-light.png at rest; Library-search-light.png while focused (Window fill, 1.5 pt Ink border, clear button).
    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        return HStack(spacing: Theme.Space.s8) {
            Icon("search")
                .foregroundStyle(Theme.ink2)
            TextField("", text: isText ? $notes.query : $model.query,
                      prompt: Text(isText ? "Search text" : "Search text in screenshots").foregroundStyle(Theme.ink2))
                .textFieldStyle(.plain)
                .font(.geist(.regular, 13))
                .foregroundStyle(Theme.ink)
                .focused($searchFocused)
                .onExitCommand { searchFocused = false }
            if !(isText ? notes.query : model.query).isEmpty {
                Button { if isText { notes.query = "" } else { model.query = "" } } label: { Icon("x", size: 14) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink2)
                    .accessibilityLabel("Clear search")
            } else if LibraryAskService.isAvailable, !isText {
                // The way into Ask (no design shows one): the sparkles, only while Ask can be used.
                Button { model.askMode = true } label: { Icon("sparkles", size: 14) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink2)
                    .help("Ask your library")
                    .accessibilityLabel("Ask your library")
            }
        }
        .padding(.horizontal, 10 + (searchFocused ? 1.5 : 1))   // 10 pt inside the border (box-sizing: border-box)
        .frame(minWidth: LibraryStyle.searchMinWidth, maxWidth: LibraryStyle.searchWidth)
        .frame(height: Theme.Control.height)
        .background(shape.fill(searchFocused ? Theme.win : Theme.s1))
        .overlay(shape.strokeBorder(searchFocused ? Theme.ink : Theme.line, lineWidth: searchFocused ? 1.5 : 1))
        .contentShape(shape)
        .onTapGesture { searchFocused = true }
    }

    private var viewSwitch: some View {
        HStack(spacing: 2) {
            segment(.grid, icon: "layout-grid", label: "Grid")
            segment(.list, icon: "list", label: "List")
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.s2))
    }

    private func segment(_ mode: LibraryModel.ViewMode, icon: String, label: String) -> some View {
        let selected = model.viewMode == mode
        return Button { model.setViewMode(mode) } label: {
            Icon(icon, size: 15)
                .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                .frame(width: 32, height: Theme.Control.segmentHeight)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.segment, style: .continuous).fill(selected ? Theme.win : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Content

struct LibraryContent: View {
    @Bindable var model: LibraryModel
    let controller: LibraryWindowController
    @State private var permission = ScreenCapturePermission.shared
    @State private var health = LibraryHealth.shared

    var body: some View {
        Group {
            if !model.loaded {
                Color.clear
            } else if model.counts.all == 0 {
                VStack(spacing: Theme.Space.s12) {
                    if !permission.isGranted {
                        PermissionBanner().padding(.top, Theme.Space.s20).padding(.horizontal, Theme.Space.s24)
                    }
                    if !health.unreadableFolders.isEmpty {
                        FolderProblemBanner(folders: health.unreadableFolders)
                            .padding(.top, permission.isGranted ? Theme.Space.s20 : 0).padding(.horizontal, Theme.Space.s24)
                    }
                    LibraryEmptyState()
                }
            } else if showsGrid {
                // The grid scrolls itself (AppKit, see LibraryGrid); banners sit above it.
                VStack(alignment: .leading, spacing: 0) {
                    if !permission.isGranted || !health.unreadableFolders.isEmpty {
                        VStack(alignment: .leading, spacing: Theme.Space.s24) {
                            if !permission.isGranted { PermissionBanner() }
                            if !health.unreadableFolders.isEmpty { FolderProblemBanner(folders: health.unreadableFolders) }
                        }
                        .padding(.top, topPadding)
                        .padding(.horizontal, Theme.Space.s24)
                    }
                    LibraryGrid(model: model, controller: controller, topInset: Theme.Space.s24)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: Theme.Space.s24) {
                            if !permission.isGranted { PermissionBanner() }
                            if !health.unreadableFolders.isEmpty { FolderProblemBanner(folders: health.unreadableFolders) }
                            if model.askMode {
                                LibraryAskResults(model: model, controller: controller)
                            } else if model.isSearching && model.visible.isEmpty {
                                LibraryNoResults(model: model)
                            } else if model.isSearching && model.viewMode == .grid {
                                LibrarySearchResults(model: model, controller: controller)
                            } else if model.visible.isEmpty {
                                FilterEmptyState(filter: model.filter)
                            } else {
                                if model.isSearching { LibrarySearchHeader(model: model) }
                                LibraryList(model: model, controller: controller)
                            }
                        }
                        .padding(.top, topPadding)
                        .padding(.horizontal, model.viewMode == .grid || model.askMode ? Theme.Space.s24 : Theme.Space.s20)
                        .padding(.bottom, Theme.Space.s24)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        // A click on empty space clears the selection (tiles and rows handle their own clicks).
                        .contentShape(Rectangle())
                        .onTapGesture { model.selection.clear() }
                    }
                    .onChange(of: model.lastMoved) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pollsScreenCapturePermission()
    }

    /// The day grid: grid view, not searching or asking, something to show.
    private var showsGrid: Bool {
        model.viewMode == .grid && !model.askMode && !model.isSearching && !model.visible.isEmpty
    }

    /// Grid 24 (Library-light), 20 above the permission banner (Permission-light), list 16 (Library-list-light).
    private var topPadding: CGFloat {
        if !permission.isGranted { return Theme.Space.s20 }
        return model.viewMode == .grid || model.askMode ? Theme.Space.s24 : Theme.Space.s16
    }
}

// MARK: - Empty state (Library-empty-light.png)

struct LibraryEmptyState: View {
    var body: some View {
        VStack(spacing: Theme.Space.s20) {
            Icon("photo-stroke15", size: 40)   // Library-empty-light.png: stroke 1.5 at 40 pt
                .foregroundStyle(Theme.ink2)
                .frame(width: 96, height: 96)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.s1))
            VStack(spacing: Theme.Space.s8) {
                Text("No captures yet")
                    .font(.geist(.semibold, 20))
                    .foregroundStyle(Theme.ink)
                Text(Self.message(settings: KappeCore.Settings.shared))
                    .font(.geist(.regular, 13))
                    .lineSpacing(Theme.lineSpacing(19, size: 13))
                    .foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.Space.s8) {
                Button { CaptureCoordinator.shared.startRegionCapture() } label: {
                    LibraryLabel(title: "Take a screenshot", icon: "camera")
                }
                .buttonStyle(LibraryButtonStyle())
                Button { LibraryImport.chooseFolder() } label: { LibraryLabel(title: "Import a folder", icon: "file-import") }
                    .buttonStyle(LibraryButtonStyle(kind: .secondary))
            }
        }
        .frame(maxWidth: 400)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension LibraryEmptyState {
    /// Library-empty-light.png's text, kept true to the current shortcut and After capture settings.
    @MainActor
    static func message(settings: KappeCore.Settings) -> String {
        let first: String
        if let shortcut = Hotkeys.shared.shortcut(.region),
           !ShortcutRules.isScreenshotKey(shortcut) || settings.useScreenshotKeys {
            first = "Press \(ShortcutRules.display(shortcut)) to take your first one."
        } else {
            first = "Choose Capture region from Kappe in the menu bar to take your first one."
        }
        let places = switch (settings.copyToClipboard, settings.showOnShelf) {
        case (true, true): "It shows up here, on your clipboard and on the Shelf."
        case (true, false): "It shows up here and on your clipboard."
        case (false, true): "It shows up here and on the Shelf."
        case (false, false): "It shows up here."
        }
        return first + " " + places
    }
}

// MARK: - Empty filters

/// A filter with nothing in it: one line in the empty state's text style, saying why.
struct FilterEmptyState: View {
    let filter: LibraryFilter

    var body: some View {
        VStack(spacing: Theme.Space.s8) {
            Text(title)
                .font(.geist(.semibold, 15))
                .foregroundStyle(Theme.ink)
            Text(detail)
                .font(.geist(.regular, 13))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 400)
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Space.s48)
    }

    private var title: String {
        switch filter {
        case .starred: "No starred captures"
        case .onShelf: "The Shelf is empty"
        case .leavingSoon: "Nothing is leaving soon"
        case .all, .text, .app: "Nothing here yet"
        }
    }

    private var detail: String {
        switch filter {
        case .starred: "Star a capture to keep it. Starred captures are never cleaned up."
        case .onShelf: "New captures land on the Shelf until you drag them away or clear it."
        case .leavingSoon: "Captures the cleanup moves to the Trash in the next 7 days show up here."
        case .all, .text, .app: "Captures you take show up here."
        }
    }
}

// MARK: - Folder notice

/// The permission banner's style: a capture folder could not be read at the last rescan.
struct FolderProblemBanner: View {
    let folders: [URL]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        HStack(spacing: 14) {
            Icon("alert-triangle", size: 20)
                .foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 2) {
                Text(folders.count == 1 ? "Kappe can’t read \(Self.display(folders[0]))" : "Kappe can’t read \(folders.count) capture folders")
                    .font(.geist(.semibold, 13))
                    .foregroundStyle(Theme.ink)
                Text("Captures there are kept. Connect the drive or allow Kappe to use the folder, then try again.")
                    .font(.geist(.regular, 12))
                    .lineSpacing(Theme.lineSpacing(17, size: 12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { LibraryServices.shared.rescanAll() } label: {
                LibraryLabel(title: "Try again", icon: "repeat")
            }
            .buttonStyle(LibraryButtonStyle())
            .fixedSize()
        }
        .padding(.vertical, 14)
        .padding(.leading, Theme.Space.s16)
        .padding(.trailing, 14)
        .background(shape.fill(Theme.s1))
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }

    static func display(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
}
