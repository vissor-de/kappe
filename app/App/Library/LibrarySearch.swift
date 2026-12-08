// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import SwiftUI

/// Library-search-light.png: "6 captures mention “invoice”", then one grid of results with snippets.
struct LibrarySearchResults: View {
    @Bindable var model: LibraryModel
    let controller: LibraryWindowController
    @State private var width: CGFloat = 672

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            LibrarySearchHeader(model: model)
            let columns = GridLayout.columns(for: Double(width))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: GridLayout.columnGap, alignment: .top), count: columns),
                      alignment: .leading, spacing: Theme.Space.s24) {
                ForEach(model.visible) { capture in
                    LibrarySearchTile(model: model, controller: controller, capture: capture)
                        .id(capture.id)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: columns, initial: true) { model.gridColumns = columns }
        }
    }
}

struct LibrarySearchHeader: View {
    let model: LibraryModel

    var body: some View {
        let count = model.visible.count
        let quoted = "“\(model.query.trimmingCharacters(in: .whitespaces))”"
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
            Text(count == 1 ? "1 capture mentions \(quoted)" : "\(count.formatted(.number)) captures mention \(quoted)")
                .font(.geist(.semibold, 15))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Text(subtitle)
                .font(.geist(.regular, 12))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
        }
    }

    /// The design's line when every result matched in its image text; otherwise where else it matched.
    private var subtitle: String {
        let hits = model.visible.compactMap { model.hit(for: $0.id) }
        if hits.allSatisfy(\.matchedText) { return "Matched in the text of each image" }
        if hits.contains(where: \.matchedText) { return "Matched in image text, names and notes" }
        return "Matched in names and notes"
    }
}

struct LibrarySearchTile: View {
    let model: LibraryModel
    let controller: LibraryWindowController
    let capture: Capture
    /// Ask-light.png: the card's line under the meta (its description) in place of the search snippet.
    var askLine: String? = nil
    static let tileHeight: CGFloat = 120   // Library-search-light.png and Ask-light.png

    var body: some View {
        let selected = model.selection.selected.contains(capture.id)
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            LibraryThumbnail(image: model.thumbnail(capture.id), radius: Theme.Radius.thumbnail)
                .frame(height: Self.tileHeight)
                .frame(maxWidth: .infinity)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: Theme.Radius.thumbnail + 3, style: .continuous)
                            .stroke(Theme.ring, lineWidth: 2)
                            .padding(-3)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(ShelfTitle.fallback(for: capture))
                    .font(.geist(.medium, 13))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(meta)
                    .font(.geist(.medium, 11))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                if model.askMode {
                    if let askLine {
                        Text(askLine)
                            .font(.geist(.regular, 12))
                            .lineSpacing(Theme.lineSpacing(17, size: 12))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(2)
                    }
                } else if let snippet {
                    snippet
                        .font(.geist(.regular, 12))
                        .lineSpacing(Theme.lineSpacing(17, size: 12))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(2)
                        .highlightMarks()
                }
            }
            .padding(.horizontal, 2)
        }
        .overlay {
            LibraryItemInteraction(model: model, controller: controller, id: capture.id, dragFrame: { bounds in
                NSRect(x: 0, y: bounds.height - Self.tileHeight, width: bounds.width, height: Self.tileHeight)
            })
        }
        .onAppear {
            model.loadThumbnail(for: capture)
            if !model.askMode { model.loadSnippet(for: capture.id) }
        }
    }

    /// "Brannow, Today, 10:12".
    private var meta: String {
        let stamp = DayGrouping.stamp(capture.createdAt, now: Date(), calendar: .current)
        guard let app = capture.sourceAppName, !app.isEmpty else { return stamp }
        return "\(app), \(stamp)"
    }

    /// The index's snippet of the image text; for a match in the note, the note.
    private var snippet: Text? {
        if let raw = model.snippets[capture.id] {
            let parsed = TextHighlight.parseSnippet(raw)
            return Highlighted.text(parsed.text, ranges: parsed.ranges)
        }
        if let note = capture.note {
            let ranges = TextHighlight.ranges(in: note, query: model.query)
            if !ranges.isEmpty { return Highlighted.text(note, ranges: ranges) }
        }
        return nil
    }
}

/// The design's match highlight: rgba(252, 203, 69, .45) behind the matched words, text colour kept,
/// 3 pt corners and 2 pt more on each side (Library-search-light.png's <mark>). On macOS 15 and later a
/// text renderer draws the rounded marks; macOS 14 gets the plain background behind the words.
enum Highlighted {
    static let mark = Color(.sRGB, red: 252 / 255, green: 203 / 255, blue: 69 / 255, opacity: 0.45)
    static let radius: CGFloat = 3
    static let sidePadding: CGFloat = 2

    /// A text with its matches marked; use with `.highlightMarks()`.
    static func text(_ text: String, ranges: [Range<String.Index>]) -> Text {
        guard #available(macOS 15, *) else { return Text(string(text, ranges: ranges)) }
        var result = Text(verbatim: "")
        var cursor = text.startIndex
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= cursor {
            if cursor < range.lowerBound { result = result + Text(verbatim: String(text[cursor..<range.lowerBound])) }
            result = result + Text(verbatim: String(text[range])).customAttribute(MarkAttribute())
            cursor = range.upperBound
        }
        if cursor < text.endIndex { result = result + Text(verbatim: String(text[cursor...])) }
        return result
    }

    /// The plain background version (macOS 14).
    static func string(_ text: String, ranges: [Range<String.Index>]) -> AttributedString {
        var result = AttributedString(text)
        for range in ranges {
            guard let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].backgroundColor = mark
        }
        return result
    }
}

@available(macOS 15, *)
private struct MarkAttribute: TextAttribute {}

/// Draws a rounded mark behind every run made by `Highlighted.text`, then the text.
@available(macOS 15, *)
private struct MarkRenderer: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line where run[MarkAttribute.self] != nil {
                let rect = run.typographicBounds.rect.insetBy(dx: -Highlighted.sidePadding, dy: 0)
                context.fill(Path(roundedRect: rect, cornerRadius: Highlighted.radius, style: .continuous), with: .color(Highlighted.mark))
            }
            context.draw(line)
        }
    }
}

extension View {
    /// Rounded match marks for a `Highlighted.text` (macOS 15 and later).
    @ViewBuilder func highlightMarks() -> some View {
        if #available(macOS 15, *) { textRenderer(MarkRenderer()) } else { self }
    }
}

/// No design for zero results: the empty state's quiet type, near the top.
struct LibraryNoResults: View {
    let model: LibraryModel

    var body: some View {
        let pending = model.captures.filter { $0.textStatus == .pending }.count
        VStack(spacing: Theme.Space.s8) {
            Text("No captures mention “\(model.query.trimmingCharacters(in: .whitespaces))”")
                .font(.geist(.semibold, 15))
                .foregroundStyle(Theme.ink)
            Text(pending > 0 && Settings.shared.recognizeText
                 ? "Text is still being read in \(LibraryStorage.countText(pending)). They show up here when it is done."
                 : "Search looks at the text in each image, and at titles, notes, apps and file names.")
                .font(.geist(.regular, 13))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 400)
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Space.s48)
    }
}
