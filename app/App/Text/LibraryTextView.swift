// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import SwiftUI

/// Values from design/screens/Text-light.png and Text-dark.png.
enum NoteViewStyle {
    static let listWidth: CGFloat = 300              // including its 1 pt right border
    static let listPadding: CGFloat = 12
    static let rowGap: CGFloat = 4
    static let rowRadius: CGFloat = 9
    static let toolbarHeight: CGFloat = 52           // including its 1 pt bottom border
    static let asideWidth: CGFloat = 200
    static let sourceThumb = CGSize(width: 200, height: 125)
}

/// The Library's Text view (Text-light.png): the note list, the note being edited and its source capture.
struct LibraryTextView: View {
    @Bindable var notes: NotesModel
    let library: LibraryModel
    let controller: LibraryWindowController

    var body: some View {
        if !notes.loaded {
            Color.clear
        } else if notes.notes.isEmpty {
            TextEmptyState()
        } else {
            HStack(spacing: 0) {
                TextNoteList(notes: notes, controller: controller)
                    .frame(width: NoteViewStyle.listWidth - 1)
                Rectangle().fill(Theme.line).frame(width: 1)
                if let selected = notes.selected {
                    TextNoteDetail(summary: selected, library: library, controller: controller)
                        .id(selected.id)
                } else {
                    TextNoResults(query: notes.query)
                }
            }
        }
    }
}

// MARK: - List

struct TextNoteList: View {
    @Bindable var notes: NotesModel
    let controller: LibraryWindowController

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: NoteViewStyle.rowGap) {
                    ForEach(notes.visible) { summary in
                        TextNoteRow(summary: summary, selected: summary.id == notes.selectedID)
                            .id(summary.id)
                            .onTapGesture { controller.selectNote(summary.id) }
                            .contextMenu { TextNoteMenu(summary: summary, controller: controller) }
                    }
                    if notes.visible.isEmpty, !notes.query.isEmpty {
                        Text("No text matches")
                            .font(.geist(.regular, 13))
                            .foregroundStyle(Theme.ink2)
                            .frame(maxWidth: .infinity)
                            .padding(.top, Theme.Space.s24)
                    }
                }
                .padding(NoteViewStyle.listPadding)
            }
            .onChange(of: notes.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
            }
        }
    }
}

/// Title 13/600, first line 12 secondary, "Brannow, today 10:40" 11/500 secondary; 10 × 12 padding, radius 9,
/// Surface 2 when selected.
struct TextNoteRow: View {
    let summary: NoteSummary
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary.note.displayTitle)
                .font(.geist(.semibold, 13))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            if !summary.preview.isEmpty {
                Text(summary.preview)
                    .font(.geist(.regular, 12))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(TextNoteCaption.text(summary))
                .font(.geist(.medium, 11))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: NoteViewStyle.rowRadius, style: .continuous).fill(selected ? Theme.s2 : .clear))
        .contentShape(RoundedRectangle(cornerRadius: NoteViewStyle.rowRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

@MainActor
enum TextNoteCaption {
    /// "Brannow, today 10:40": the source app, then when the note was kept.
    static func text(_ summary: NoteSummary) -> String {
        let stamp = EditorSession.stamp(summary.note.createdAt)
        guard let app = summary.appName, !app.isEmpty else { return stamp.prefix(1).uppercased() + stamp.dropFirst() }
        return "\(app), \(stamp)"
    }
}

/// The list's context menu: the design's actions.
struct TextNoteMenu: View {
    let summary: NoteSummary
    let controller: LibraryWindowController

    var body: some View {
        Button("Copy Text") { controller.copyNote(summary.id, markdown: false) }
        Button("Copy as Markdown") { controller.copyNote(summary.id, markdown: true) }
        if NoteCleanupService.shared.isAvailable {
            Divider()
            Button("Clean Up with Apple Intelligence") { NoteCleanupService.shared.cleanUp(summary.id) }
                .disabled(controller.notes.cleaning.contains(summary.id))
        }
        Divider()
        if let capture = summary.note.captureID {
            Button("Open Source Capture") { EditorServices.open(capture) }
        }
        Button("Show in Finder") { controller.revealNote(summary.note) }
        Divider()
        Button("Move to Trash") { controller.trashNote(summary.id) }
    }
}

// MARK: - Note

struct TextNoteDetail: View {
    let summary: NoteSummary
    let library: LibraryModel
    let controller: LibraryWindowController
    @State private var body_: String?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .frame(height: NoteViewStyle.toolbarHeight - 1)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(alignment: .top, spacing: Theme.Space.s32) {
                Group {
                    if let text = body_ {
                        NoteTextEditor(noteID: summary.id, text: text, modified: summary.note.modifiedAt,
                                       replacement: controller.notes.replacement,
                                       changed: { id, body in controller.noteChanged(id, body: body) },
                                       cleanedChanged: { id, cleaned in controller.setNoteCleaned(id, cleaned) },
                                       replaced: { token in
                                           if controller.notes.replacement?.token == token { controller.notes.replacement = nil }
                                       })
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let id = summary.note.captureID, let capture = library.capture(id) {
                    TextSource(capture: capture, appName: summary.appName, library: library)
                        .frame(width: NoteViewStyle.asideWidth)
                }
            }
            .padding(.top, 28)
            .padding(.leading, Theme.Space.s32)
            .padding(.trailing, 40)
            .padding(.bottom, Theme.Space.s32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: summary.note.modifiedAt) { await load() }
    }

    /// The body from the index; again when the file changed outside Kappe (the editor keeps text being typed).
    private func load() async {
        guard let text = await controller.notes.body(for: summary.id) else { return }
        body_ = text
    }

    /// "Cleaned up by Apple Intelligence" (only for a cleaned-up note), Copy as Markdown, Copy text.
    private var toolbar: some View {
        HStack(spacing: Theme.Space.s8) {
            if controller.notes.cleaning.contains(summary.id) {
                // While the action runs (no design: the same line, in progress).
                HStack(spacing: 6) {
                    Icon("sparkles", size: 13)
                    Text("Cleaning up with Apple Intelligence…").font(.geist(.medium, 12))
                }
                .foregroundStyle(Theme.ink2)
                .accessibilityElement(children: .combine)
            } else if summary.note.aiCleaned {
                HStack(spacing: 6) {
                    Icon("sparkles", size: 13)
                    Text("Cleaned up by Apple Intelligence").font(.geist(.medium, 12))
                }
                .foregroundStyle(Theme.ink2)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Button { controller.copyNote(summary.id, markdown: true) } label: { Text("Copy as Markdown") }
                .buttonStyle(LibraryButtonStyle(kind: .secondary))
                .fixedSize()
            Button { controller.copyNote(summary.id, markdown: false) } label: { LibraryLabel(title: "Copy text", icon: "copy") }
                .buttonStyle(LibraryButtonStyle())
                .fixedSize()
        }
        .padding(.leading, 28)
        .padding(.trailing, Theme.Space.s20)
    }
}

/// "Source" 12/600, the capture 200 × 125 (radius 10; a click opens it), "Brannow, today 10:40" 12 secondary,
/// Show capture.
struct TextSource: View {
    let capture: Capture
    let appName: String?
    let library: LibraryModel
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Source")
                .font(.geist(.semibold, 12))
                .foregroundStyle(Theme.ink)
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous)
            Button { EditorServices.open(capture.id) } label: {
                shape.fill(Theme.s1)
                    .overlay {
                        if let image = image ?? library.thumbnail(capture.id) {
                            Image(decorative: image, scale: 2)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fill)
                        }
                    }
                    .frame(width: NoteViewStyle.sourceThumb.width, height: NoteViewStyle.sourceThumb.height)
                    .clipShape(shape)
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .help("Open the capture")
            .accessibilityLabel("Open the source capture")
            Text(caption)
                .font(.geist(.regular, 12))
                .foregroundStyle(Theme.ink2)
                .lineLimit(2)
            Button { EditorServices.open(capture.id) } label: { LibraryLabel(title: "Show capture", icon: "photo") }
                .buttonStyle(LibraryButtonStyle(kind: .secondary, fillsWidth: true))   // Text-light.png: as wide as the panel
        }
        .task(id: Key(id: capture.id, path: capture.relativePath, edited: capture.editedAt)) { await loadImage() }
    }

    private struct Key: Hashable {
        let id: UUID
        let path: String
        let edited: Date?
    }

    private var caption: String {
        let stamp = EditorSession.stamp(capture.createdAt)
        guard let app = capture.sourceAppName ?? appName, !app.isEmpty else { return stamp.prefix(1).uppercased() + stamp.dropFirst() }
        return "\(app), \(stamp)"
    }

    private func loadImage() async {
        let cache = library.cache, id = capture.id, source = library.fileURL(for: capture)
        image = await Task.detached(priority: .userInitiated) { ThumbBox(cache.thumbnail(id: id, source: source)) }.value.image
    }
}

// MARK: - Empty states

/// No notes yet (no design: the Library's empty state type, in the Text view's words).
struct TextEmptyState: View {
    var body: some View {
        VStack(spacing: Theme.Space.s8) {
            Icon("file-text", size: 24)
                .foregroundStyle(Theme.ink2)
                .padding(.bottom, Theme.Space.s4)
            Text("No text kept yet")
                .font(.geist(.semibold, 15))
                .foregroundStyle(Theme.ink)
            Text("Choose Keep as Text on a capture, or after Grab Text, to keep its words here.")
                .font(.geist(.regular, 13))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TextNoResults: View {
    let query: String

    var body: some View {
        Text(query.isEmpty ? "" : "No text matches “\(query)”")
            .font(.geist(.regular, 13))
            .foregroundStyle(Theme.ink2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
