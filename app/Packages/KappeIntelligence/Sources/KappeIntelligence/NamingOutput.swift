// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A title and description as the model returned them, before `NamingValidator`.
public struct RawNaming: Sendable, Equatable {
    public var title: String
    public var description: String

    public init(title: String, description: String) {
        self.title = title
        self.description = description
    }
}

/// A checked result, ready to store.
public struct Naming: Sendable, Equatable {
    public let title: String
    public let description: String
}

/// Cleans model output and rejects what cannot be fixed. Title: 3–7 words, sentence case, no quotes,
/// no trailing period. Description: one or two plain sentences, at most 220 characters.
public enum NamingValidator {
    public static let minWords = 3
    public static let maxWords = 7
    public static let maxDescription = 220

    public enum Failure: Error, Equatable {
        case titleTooShort(String)
        case emptyDescription
    }

    public static func validate(_ raw: RawNaming) throws -> Naming {
        guard let title = title(raw.title) else { throw Failure.titleTooShort(raw.title) }
        guard let description = description(raw.description) else { throw Failure.emptyDescription }
        return Naming(title: title, description: description)
    }

    // MARK: Title

    /// Words cut down to 7 (trailing joining words dropped), quotes and trailing punctuation removed,
    /// sentence case. Nil when fewer than 3 words are left.
    public static func title(_ raw: String) -> String? {
        var words = stripQuotes(collapse(raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""))
            .split(separator: " ").map(String.init)
        if words.count > maxWords { words = Array(words.prefix(maxWords)) }
        while let last = words.last, joiningWords.contains(trimTrailing(last).lowercased()) { words.removeLast() }
        guard !words.isEmpty else { return nil }
        words[words.count - 1] = trimTrailing(words[words.count - 1])
        if words[words.count - 1].isEmpty { words.removeLast() }
        guard words.count >= minWords else { return nil }
        return sentenceCase(words).joined(separator: " ")
    }

    /// Words that cannot end a title cut at 7 words.
    static let joiningWords: Set<String> = ["a", "an", "the", "and", "or", "of", "in", "on", "with", "for", "to",
                                            "at", "from", "by", "into", "about", "&", "-", "–", "—"]

    /// The first letter upper case. When the model wrote Title Case (most later words capitalised),
    /// plain capitalised words go lower case; acronyms (API) and mixed case (iPhone, GitHub) stay.
    static func sentenceCase(_ words: [String]) -> [String] {
        guard let first = words.first else { return words }
        var out = words
        out[0] = first.prefix(1).uppercased() + first.dropFirst()
        let rest = words.dropFirst().filter { $0.first?.isLetter == true }
        let capitalised = rest.filter { isCapitalised($0) || isAllCaps($0) || isMixed($0) }
        if !rest.isEmpty, capitalised.count * 2 > rest.count {
            for i in out.indices.dropFirst() where isCapitalised(out[i]) {
                out[i] = out[i].lowercased()
            }
        }
        return out
    }

    /// "Settings": an upper-case letter, then only lower-case letters (punctuation allowed).
    static func isCapitalised(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        guard let first = letters.first, first.isUppercase, letters.count > 1 else { return false }
        return letters.dropFirst().allSatisfy(\.isLowercase)
    }

    static func isAllCaps(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        return letters.count > 1 && letters.allSatisfy(\.isUppercase)
    }

    static func isMixed(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        return letters.dropFirst().contains(where: \.isUppercase) && letters.contains(where: \.isLowercase)
    }

    static let quotes: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "«", "»", "„", "`"]

    /// Quotes around the whole text or around words go; apostrophes inside words (Today’s) stay.
    static func stripQuotes(_ text: String) -> String {
        let words = text.split(separator: " ").map { word -> String in
            var w = Substring(word)
            while let c = w.first, quotes.contains(c) { w = w.dropFirst() }
            while let c = w.last, quotes.contains(c) { w = w.dropLast() }
            // A quote stuck to trailing punctuation: "word".
            if let c = w.last, ".,:;!?".contains(c) {
                var inner = w.dropLast()
                while let q = inner.last, quotes.contains(q) { inner = inner.dropLast() }
                w = inner + String(c)
            }
            return String(w)
        }
        return words.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Trailing periods, colons, commas and similar go.
    static func trimTrailing(_ word: String) -> String {
        var w = Substring(word)
        while let c = w.last, ".,:;!…-–—".contains(c) || quotes.contains(c) { w = w.dropLast() }
        return String(w)
    }

    // MARK: Description

    /// Plain text on one line, at most two sentences and 220 characters, ending in a full stop.
    /// A first sentence longer than 220 characters is cut at a word and gets "…". Nil when empty.
    public static func description(_ raw: String) -> String? {
        var text = collapse(raw.replacingOccurrences(of: "\n", with: " "))
        while let c = text.first, quotes.contains(c) { text.removeFirst() }
        while let c = text.last, quotes.contains(c) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let sentences = Array(splitSentences(text).prefix(2))
        var out = ""
        for sentence in sentences {
            let next = out.isEmpty ? sentence : out + " " + sentence
            if next.count <= maxDescription { out = next } else { break }
        }
        if out.isEmpty, let first = sentences.first {
            out = cut(first, to: maxDescription - 1) + "…"
        }
        if let last = out.last, !".!?…".contains(last), out.count < maxDescription { out += "." }
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    /// Sentences end at ". ", "! " or "? " (and at the end of the text).
    static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            current.append(c)
            let atBreak = ".!?".contains(c) && (i + 1 == chars.count || chars[i + 1] == " ")
            if atBreak {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences
    }

    /// At most `limit` characters, cut after a whole word, trailing punctuation removed.
    static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let prefix = String(text.prefix(limit))
        let words = prefix.split(separator: " ")
        let whole = words.count > 1 ? words.dropLast().joined(separator: " ") : prefix
        return trimTrailing(whole)
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
