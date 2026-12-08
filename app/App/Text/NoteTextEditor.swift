// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeLibrary
import SwiftUI

/// The note editor (Text-light.png, centre): plain Markdown text in Geist. The text stays Markdown (no rich
/// formatting is stored); lines are only styled as the design sets them: a "# " heading 24/30 semibold,
/// body 14/22, table rows 13, Markdown markers in the tertiary ink.
struct NoteTextEditor: NSViewRepresentable {
    let noteID: UUID
    let text: String
    /// The note's modification date: a newer one with different text (changed outside Kappe) replaces
    /// the editor's text while nothing is being typed.
    let modified: Date
    /// Clean up with Apple Intelligence: put in place as one undo step once this note is shown.
    var replacement: NoteReplacement?
    let changed: @MainActor (UUID, String) -> Void
    /// The clean-up was applied (true), undone (false) or redone (true).
    var cleanedChanged: @MainActor (UUID, Bool) -> Void = { _, _ in }
    /// The replacement with this token is in the text.
    var replaced: @MainActor (UUID) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(changed: changed) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.insertionPointColor = NSColor(Theme.ink)
        textView.typingAttributes = NoteStyler.body
        textView.setAccessibilityLabel("Note")
        context.coordinator.load(text, id: noteID, modified: modified, into: textView)
        context.coordinator.cleanedChanged = cleanedChanged
        applyReplacement(textView, context.coordinator)
        return scroll
    }

    private func applyReplacement(_ textView: NSTextView, _ coordinator: Coordinator) {
        guard let replacement, replacement.id == noteID, coordinator.id == noteID else { return }
        coordinator.replace(with: replacement, in: textView)
        let token = replacement.token, replaced = replaced
        DispatchQueue.main.async { replaced(token) }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        context.coordinator.changed = changed
        context.coordinator.cleanedChanged = cleanedChanged
        let coordinator = context.coordinator
        if coordinator.id != noteID {
            coordinator.load(text, id: noteID, modified: modified, into: textView)
        } else if modified > coordinator.modified, !coordinator.editing, textView.string != text {
            coordinator.load(text, id: noteID, modified: modified, into: textView)
        }
        applyReplacement(textView, coordinator)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.idleTask?.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var changed: @MainActor (UUID, String) -> Void
        var cleanedChanged: @MainActor (UUID, Bool) -> Void = { _, _ in }
        var id: UUID?
        private var appliedToken: UUID?
        var modified = Date.distantPast
        /// Typing in the last second: an outside change does not replace the text meanwhile.
        var editing = false
        var idleTask: Task<Void, Never>?

        init(changed: @escaping @MainActor (UUID, String) -> Void) {
            self.changed = changed
        }

        func load(_ text: String, id: UUID, modified: Date, into textView: NSTextView) {
            self.id = id
            self.modified = modified
            let selection = textView.selectedRange()
            textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: NoteStyler.body))
            if let storage = textView.textStorage { NoteStyler.style(storage) }
            textView.undoManager?.removeAllActions()
            if selection.location <= (text as NSString).length { textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0)) }
        }

        /// The cleaned text in place of the whole text, as one undo step that also flips the note's
        /// "cleaned up" state back and forth.
        func replace(with replacement: NoteReplacement, in textView: NSTextView) {
            guard appliedToken != replacement.token, let id, let storage = textView.textStorage else { return }
            appliedToken = replacement.token
            guard textView.string != replacement.body else {
                cleanedChanged(id, true)
                return
            }
            let undo = textView.undoManager
            textView.breakUndoCoalescing()
            undo?.beginUndoGrouping()
            let all = NSRange(location: 0, length: storage.length)
            if textView.shouldChangeText(in: all, replacementString: replacement.body) {
                storage.replaceCharacters(in: all, with: NSAttributedString(string: replacement.body, attributes: NoteStyler.body))
                textView.didChangeText()
            }
            setCleaned(true, id: id, undo: undo)
            undo?.setActionName("Clean Up")
            undo?.endUndoGrouping()
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scrollToBeginningOfDocument(nil)
        }

        private func setCleaned(_ cleaned: Bool, id: UUID, undo: UndoManager?) {
            cleanedChanged(id, cleaned)
            undo?.registerUndo(withTarget: self) { coordinator in
                MainActor.assumeIsolated { coordinator.setCleaned(!cleaned, id: id, undo: undo) }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, let id, let storage = textView.textStorage else { return }
            NoteStyler.style(storage)
            textView.typingAttributes = NoteStyler.body
            editing = true
            idleTask?.cancel()
            idleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.editing = false
            }
            changed(id, textView.string)
        }
    }
}

/// Line styles for the note editor (Text-light.png).
@MainActor
enum NoteStyler {
    private static func font(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    private static func paragraph(lineHeight: CGFloat, indent: CGFloat = 0, firstLineIndent: CGFloat = 0,
                                  spacingBefore: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.headIndent = indent
        style.firstLineHeadIndent = firstLineIndent
        style.paragraphSpacingBefore = spacingBefore
        return style
    }

    /// Text-light.png's article: 18 pt between blocks, so the blank line that separates two blocks is 18 high.
    static let blockGap: CGFloat = 18
    /// A list is indented 20 pt (the marker sits in that room) and its items are 2 pt apart.
    static let listIndent: CGFloat = 20
    static let listItemGap: CGFloat = 2

    /// Body text: 14/22 regular, Ink.
    static var body: [NSAttributedString.Key: Any] {
        [.font: font("Geist-Regular", 14, .regular), .foregroundColor: NSColor(Theme.ink),
         .paragraphStyle: paragraph(lineHeight: 22)]
    }

    private static let heading1: [NSAttributedString.Key: Any] = [
        .font: font("Geist-SemiBold", 24, .semibold), .kern: -0.24, .paragraphStyle: paragraph(lineHeight: 30)]
    private static let heading2: [NSAttributedString.Key: Any] = [
        .font: font("Geist-SemiBold", 18, .semibold), .paragraphStyle: paragraph(lineHeight: 26)]
    private static let heading3: [NSAttributedString.Key: Any] = [
        .font: font("Geist-SemiBold", 15, .semibold), .paragraphStyle: paragraph(lineHeight: 22)]
    /// Table rows: 13 as the design's cells; the header row 12/600 secondary.
    private static let tableRow: [NSAttributedString.Key: Any] = [
        .font: font("Geist-Regular", 13, .regular), .paragraphStyle: paragraph(lineHeight: 20)]

    /// Restyles every line from its Markdown prefix. Notes are short, so the whole text is styled at once.
    static func style(_ storage: NSTextStorage) {
        let text = storage.string as NSString
        let marker = NSColor(Theme.ink3)
        storage.beginEditing()
        storage.setAttributes(body, range: NSRange(location: 0, length: text.length))
        var location = 0
        var previousWasTable = false
        var previousWasList = false
        while location < text.length {
            let range = text.paragraphRange(for: NSRange(location: location, length: 0))
            let line = text.substring(with: range).trimmingCharacters(in: .newlines)
            let leading = line.prefix(while: { $0 == " " }).count
            let trimmed = line.dropFirst(leading)
            var markerLength = 0
            var isTable = false
            var isList = false
            if trimmed.isEmpty {
                storage.addAttribute(.paragraphStyle, value: paragraph(lineHeight: blockGap), range: range)
            } else if trimmed.hasPrefix("# ") {
                storage.addAttributes(heading1, range: range)
                markerLength = 2
            } else if trimmed.hasPrefix("## ") {
                storage.addAttributes(heading2, range: range)
                markerLength = 3
            } else if let hashes = headingLevel(trimmed), hashes >= 3 {
                storage.addAttributes(heading3, range: range)
                markerLength = hashes + 1
            } else if trimmed.hasPrefix("|") {
                isTable = true
                storage.addAttributes(tableRow, range: range)
                // Pipes and rule lines in the tertiary ink; the first row (the header) semibold, secondary.
                let isRule = trimmed.allSatisfy { "|-: ".contains($0) }
                if !previousWasTable, !isRule {
                    storage.addAttributes([.font: font("Geist-SemiBold", 12, .semibold), .foregroundColor: NSColor(Theme.ink2)], range: range)
                }
                for (offset, ch) in line.enumerated() where ch == "|" || isRule {
                    storage.addAttribute(.foregroundColor, value: marker, range: NSRange(location: range.location + offset, length: 1))
                }
            } else if let bullet = listMarker(trimmed) {
                markerLength = bullet
                isList = true
                // The text starts 20 pt in on every line; the marker (kept, it is the Markdown) sits before it.
                let width = (String(trimmed.prefix(bullet)) as NSString).size(withAttributes: [.font: font("Geist-Regular", 14, .regular)]).width
                storage.addAttribute(.paragraphStyle,
                                     value: paragraph(lineHeight: 22, indent: listIndent, firstLineIndent: max(0, listIndent - width),
                                                      spacingBefore: previousWasList ? listItemGap : 0),
                                     range: range)
            } else if trimmed.hasPrefix("> ") {
                markerLength = 2
                storage.addAttribute(.foregroundColor, value: NSColor(Theme.ink2), range: range)
            }
            if markerLength > 0 {
                storage.addAttribute(.foregroundColor, value: marker,
                                     range: NSRange(location: range.location + leading, length: min(markerLength, range.length - leading)))
            }
            previousWasTable = isTable
            previousWasList = isList
            location = NSMaxRange(range)
        }
        // Links (Text-light.png: "fennick.co/shipping") in Ink, underlined.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: storage.string, range: NSRange(location: 0, length: text.length)) {
                storage.addAttributes([.foregroundColor: NSColor(Theme.ink), .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .underlineColor: NSColor(Theme.ink)], range: match.range)
            }
        }
        storage.endEditing()
    }

    private static func headingLevel(_ line: Substring) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard hashes > 0, hashes <= 6, line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    /// Length of a list marker ("- ", "* ", "+ ", "12. ") at the start of a line.
    private static func listMarker(_ line: Substring) -> Int? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) { return 2 }
        let digits = line.prefix(while: \.isNumber).count
        if digits > 0, digits < 4, line.dropFirst(digits).hasPrefix(". ") { return digits + 2 }
        return nil
    }
}
