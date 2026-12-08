// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeIntelligence
import KappeLibrary
import KappeShelf
import SwiftUI

/// Detail pane (Library-light.png, right): preview, title, file name, actions, facts and the note.
/// Actions apply to the whole selection; the pane shows the focused capture.
struct LibraryDetail: View {
    let model: LibraryModel
    let controller: LibraryWindowController
    let capture: Capture
    @State private var preview: CGImage?

    private var targets: [UUID] {
        let ids = model.selectedIDs
        return ids.contains(capture.id) ? ids : [capture.id]
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Theme.Space.s20) {
                previewImage
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text(ShelfTitle.fallback(for: capture))
                        .font(.geist(.semibold, 15))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(capture.fileName)
                        .font(.geist(.regular, 12))
                        .foregroundStyle(Theme.ink2)
                        .textSelection(.enabled)
                }
                HStack(spacing: Theme.Space.s8) {
                    Button { controller.copy(targets) } label: { LibraryLabel(title: "Copy", icon: "copy") }
                        .buttonStyle(LibraryButtonStyle())
                    Button { controller.copyForAI(targets) } label: { LibraryLabel(title: "Copy for AI", icon: "sparkles") }
                        .buttonStyle(LibraryButtonStyle(kind: .secondary))
                        .help("Copy for AI (⇧⌘C)")
                }
                if !model.askMode { iconRow }
                // Ask-light.png: the description, then App and Captured; no icon row, text or note.
                if model.askMode {
                    askDescription
                    VStack(alignment: .leading, spacing: 10) {
                        if let app = capture.sourceAppName, !app.isEmpty { fact("App", app) }
                        fact("Captured", DayGrouping.stamp(capture.createdAt, now: Date(), calendar: .current, weekday: true))
                    }
                    .padding(.top, Theme.Space.s16)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                } else if model.isSearching {
                    LibraryRecognizedText(model: model, capture: capture)
                    facts
                } else {
                    facts
                    LibraryRecognizedText(model: model, capture: capture)
                }
                if !model.askMode { LibraryNoteField(capture: capture, autosave: controller.captureNoteAutosave) }
            }
            .padding(Theme.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: PreviewKey(id: capture.id, path: capture.relativePath, edited: capture.editedAt)) { await loadPreview() }
    }

    private struct PreviewKey: Hashable {
        let id: UUID
        let path: String
        let edited: Date?
    }

    /// The whole capture, fitted in the design's 280 × 175 frame.
    private var previewImage: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous)
        return shape.fill(Theme.s1)
            .overlay {
                if let image = preview ?? model.thumbnail(capture.id) {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
            }
            .clipShape(shape)
            .frame(width: LibraryStyle.preview.width, height: LibraryStyle.preview.height)
            .overlay {
                LibraryItemInteraction(model: model, controller: controller, id: capture.id, selects: false, dragFrame: { $0 })
            }
    }

    private func loadPreview() async {
        let cache = model.cache, id = capture.id, source = model.fileURL(for: capture)
        preview = nil
        preview = await Task.detached(priority: .userInitiated) { ThumbBox(cache.thumbnail(id: id, source: source)) }.value.image
    }

    private var iconRow: some View {
        HStack(spacing: 6) {
            iconButton("pencil", "Edit") { controller.edit(capture.id) }
            iconButton("pin", "Pin") { PinController.shared.pin(targets) }
            iconButton(capture.starred ? "star-filled" : "star", capture.starred ? "Unstar" : "Star") {
                controller.toggleStar(targets)
            }
            iconButton("folder-open", "Show in Finder") { controller.reveal(targets) }
            iconButton("trash", "Move to Trash") { controller.delete(targets) }
        }
    }

    /// Ask-light.png: "Description" 12/600 with "✦ Apple Intelligence", then the text 12/18, secondary.
    @ViewBuilder private var askDescription: some View {
        if let description = capture.aiDescription, !description.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                HStack {
                    Text("Description")
                        .font(.geist(.semibold, 12))
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    AppleIntelligenceLabel()
                }
                Text(description)
                    .font(.geist(.regular, 12))
                    .lineSpacing(Theme.lineSpacing(18, size: 12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.top, Theme.Space.s16)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let app = capture.sourceAppName, !app.isEmpty { fact("App", app) }
            fact("Size", "\(capture.width) × \(capture.height), \(Self.scaleText(capture.scale))")
            fact("Captured", DayGrouping.stamp(capture.createdAt, now: Date(), calendar: .current, seconds: true, weekday: true))
        }
        .padding(.top, Theme.Space.s16)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    /// "2x", "1.5x".
    static func scaleText(_ scale: Double) -> String {
        scale.rounded() == scale ? "\(Int(scale))x" : "\(scale.formatted(.number.precision(.fractionLength(0...2))))x"
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.s16) {
            Text(label).foregroundStyle(Theme.ink2)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing)
        }
        .font(.geist(.regular, 12))
        .frame(minHeight: 16)
    }

    private func iconButton(_ icon: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) { Icon(icon) }
            .buttonStyle(LibraryIconButtonStyle())
            .disabled(!enabled)
            .help(label)
            .accessibilityLabel(label)
    }
}

/// Note, saved to captures.note while typing (after a short pause), when focus leaves, when another
/// capture is shown, when the Library closes and when Kappe quits (`captureNoteAutosave`).
struct LibraryNoteField: View {
    let capture: Capture
    let autosave: NoteAutosave
    @State private var text = ""
    @State private var editingID: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            Text("Note")
                .font(.geist(.semibold, 12))
                .foregroundStyle(Theme.ink)
            TextField("", text: $text, prompt: Text("Add a note").foregroundStyle(Theme.ink3), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.geist(.regular, 12))
                .foregroundStyle(Theme.ink)
                .lineLimit(3...10)
                .focused($focused)
                .padding(.horizontal, 10)
                .padding(.vertical, Theme.Space.s8)
                .background(shape.fill(focused ? Theme.win : Theme.s1))
                .overlay(shape.strokeBorder(focused ? Theme.ink : Theme.line, lineWidth: focused ? 1.5 : 1))
                .onExitCommand { focused = false }
        }
        .padding(.top, Theme.Space.s16)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .onAppear(perform: load)
        .onChange(of: capture.id) {
            flush()   // the previous capture's note
            load()
        }
        .onChange(of: capture.note) { if !focused { load() } }
        .onChange(of: focused) { if !focused { flush() } }
        .onChange(of: text) {
            // Typing (only a focused field is typed in): saved after a pause, or by a flush before that.
            if focused, let id = editingID { autosave.changed(id: id, body: text) }
        }
    }

    private func load() {
        text = capture.note ?? ""
        editingID = capture.id
    }

    private func flush() {
        Task { await autosave.flush() }
    }
}

/// "Text in image" (Library-light.png): the recognised text, selectable, with Copy text; matches are
/// highlighted while searching (Library-search-light.png). A quiet line while recognition is queued.
struct LibraryRecognizedText: View {
    let model: LibraryModel
    let capture: Capture
    @Environment(Settings.self) private var settings
    @State private var text: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            HStack(spacing: Theme.Space.s8) {
                Text("Text in image")
                    .font(.geist(.semibold, 12))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                if let text, !text.isEmpty {
                    Button(copied ? "Copied" : "Copy text") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                    }
                    .buttonStyle(.plain)
                    .font(.geist(.medium, 12))
                    .foregroundStyle(Theme.ink2)
                }
            }
            body(for: capture.textStatus)
                .font(.geist(.regular, 12))
                .lineSpacing(Theme.lineSpacing(model.isSearching ? 18 : 17, size: 12))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Theme.Space.s16)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .task(id: TextKey(id: capture.id, status: capture.textStatus)) {
            copied = false
            text = capture.textStatus == .done ? await model.recognizedText(capture.id) : nil
        }
    }

    private struct TextKey: Hashable {
        let id: UUID
        let status: Capture.TextStatus
    }

    @ViewBuilder private func body(for status: Capture.TextStatus) -> some View {
        switch status {
        case .done:
            if let text, !text.isEmpty {
                (model.isSearching ? Highlighted.text(text, ranges: TextHighlight.ranges(in: text, query: model.query)) : Text(verbatim: text))
                    .highlightMarks()
                    .textSelection(.enabled)
            } else if text != nil {
                Text("No text found.")
            } else {
                Text(" ")
            }
        case .pending:
            Text(settings.recognizeText ? "Reading the text…" : "Text recognition is off in Settings › Library.")
        case .failed:
            Text("Couldn’t read the text in this image.")
        }
    }
}
