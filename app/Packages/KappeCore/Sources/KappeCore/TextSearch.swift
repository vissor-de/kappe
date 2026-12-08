// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Builds FTS5 queries from what the user types: every word must match, the last one as a prefix
/// ("invo" finds "invoice"). Diacritics and case are handled by the tables' unicode61 tokenizer.
public enum FTSQuery {
    /// Words as the tokenizer sees them: letters and digits, everything else separates.
    public static func words(_ text: String) -> [String] {
        text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// Nil when there is nothing to search for. Words are quoted, so FTS5 syntax in the input is inert.
    public static func make(_ text: String) -> String? {
        let words = words(text)
        guard !words.isEmpty else { return nil }
        let endsWithSeparator = text.last.map { !($0.isLetter || $0.isNumber) } ?? false
        return words.enumerated().map { index, word in
            let quoted = "\"\(word.replacingOccurrences(of: "\"", with: "\"\""))\""
            return index == words.count - 1 && !endsWithSeparator ? quoted + "*" : quoted
        }.joined(separator: " ")
    }
}

/// A search result: the capture and, when its recognised text matched, a snippet with the matches
/// between `SearchHit.markStart` and `SearchHit.markEnd`.
public struct SearchHit: Sendable, Equatable {
    public static let markStart: Character = "\u{1}"
    public static let markEnd: Character = "\u{2}"
    public static let ellipsis = "…"

    public let id: UUID
    public let snippet: String?
    /// True when the recognised text (or the kept text, a Text note) matched, not only the title, note,
    /// app or file name.
    public let matchedText: Bool

    public init(id: UUID, snippet: String?, matchedText: Bool? = nil) {
        self.id = id
        self.snippet = snippet
        self.matchedText = matchedText ?? (snippet != nil)
    }
}
