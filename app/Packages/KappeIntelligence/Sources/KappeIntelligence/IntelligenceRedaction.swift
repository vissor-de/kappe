// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeVision
#if canImport(FoundationModels)
import FoundationModels
#endif

// Smarter redaction (Settings › Intelligence): a second RedactionPass after the rule-based one. The
// on-device model reads the recognised text and names the personal data about people in it; every span
// is found again in the OCR text and mapped to word boxes the same way as the rule-based matches.

/// One span as the model returned it, before validation.
public struct RawRedactionSpan: Equatable, Sendable {
    public var text: String
    /// "person name", "postal address" or "other personal detail".
    public var kind: String
    public var reason: String

    public init(text: String, kind: String, reason: String) {
        self.text = text
        self.kind = kind
        self.reason = reason
    }
}

/// A span that passed validation.
public struct RedactionSpan: Equatable, Sendable {
    public var text: String
    public var kind: RedactionKind
    public var reason: String
}

/// Reads text and returns the sensitive spans in it. Replaced by a mock in tests: no test calls the model.
public protocol RedactionModel: Sendable {
    func spans(in text: String) async throws -> [RawRedactionSpan]
}

public enum RedactionPrompt {
    /// The text sent is cut to this many characters, at a line break (the model's context is 4096 tokens).
    public static let maxCharacters = 4000
    /// More spans than this in one answer are ignored.
    public static let maxSpans = 40

    /// The kinds the model may return, and what they become.
    public static let kinds: [String: RedactionKind] = [
        "person name": .personName,
        "postal address": .address,
        "other personal detail": .personalDetail,
    ]

    public static let instructions = """
    You find personal data about people in text recognised from a screenshot, so it can be hidden before \
    the screenshot is shared. Mark only personal data about people: a person's name, a postal address, or \
    another personal detail such as a date of birth or an ID number. Never mark product names, company \
    names, UI labels, public places or code identifiers. When unsure, leave it out. Copy each span exactly \
    as it appears in the text.
    """

    /// The lines joined with newlines, cut to `maxCharacters` at the last whole line.
    public static func text(_ full: String) -> String {
        guard full.count > maxCharacters else { return full }
        let cut = full.prefix(maxCharacters)
        if let lastBreak = cut.lastIndex(of: "\n") { return String(cut[..<lastBreak]) }
        return String(cut)
    }

    public static func prompt(_ text: String) -> String {
        "Text from the screenshot:\n\n\(text)"
    }

    /// Drops spans with no text or an unknown kind, trims them, keeps the first of each text and kind.
    public static func validate(_ raw: [RawRedactionSpan]) -> [RedactionSpan] {
        var seen = Set<String>()
        var result: [RedactionSpan] = []
        for span in raw.prefix(maxSpans) {
            let text = span.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = span.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !text.isEmpty, let kind = kinds[key], seen.insert("\(key)|\(text)").inserted else { continue }
            result.append(RedactionSpan(text: text, kind: kind, reason: span.reason.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return result
    }
}

/// Finds a span in the joined OCR text: exact (case-sensitive) first, then ignoring case. Whitespace in the
/// span matches any run of whitespace, so a span over two lines matches across the line break.
public enum SpanMatcher {
    public static func ranges(of span: String, in full: String) -> [NSRange] {
        let tokens = span.split(whereSeparator: { $0.isWhitespace }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !tokens.isEmpty else { return [] }
        let pattern = tokens.joined(separator: "\\s+")
        let whole = NSRange(location: 0, length: (full as NSString).length)
        for options: NSRegularExpression.Options in [[], [.caseInsensitive]] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
            let found = regex.matches(in: full, range: whole).map(\.range)
            if !found.isEmpty { return found }
        }
        return []
    }
}

/// The Apple Intelligence pass. Unmatched spans are dropped; every match becomes a suggestion with the
/// intelligence source (the review shows the sparkle and "found by Apple Intelligence").
public struct IntelligenceRedactionPass: RedactionPass {
    public static let timeout: Duration = .seconds(20)

    let model: any RedactionModel
    let timeout: Duration

    public init(model: any RedactionModel = SystemRedactionModel(), timeout: Duration = Self.timeout) {
        self.model = model
        self.timeout = timeout
    }

    public func suggestions(for lines: [TextRecognizer.Line]) async throws -> [RedactionSuggestion] {
        let text = RedactionText(lines)
        let sent = RedactionPrompt.text(text.full)
        guard !sent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let model = model
        let raw = try await NamingQueue.withTimeout(timeout) { try await model.spans(in: sent) }
        return Self.suggestions(RedactionPrompt.validate(raw), in: text)
    }

    /// Each span at every place it occurs, as suggestions; overlapping ones keep the first.
    public static func suggestions(_ spans: [RedactionSpan], in text: RedactionText) -> [RedactionSuggestion] {
        var result: [RedactionSuggestion] = []
        for span in spans {
            for range in SpanMatcher.ranges(of: span.text, in: text.full) {
                guard let suggestion = text.suggestion(kind: span.kind, range: range, source: .intelligence),
                      !result.contains(where: { $0.id == suggestion.id || $0.overlaps(suggestion) }) else { continue }
                result.append(suggestion)
            }
        }
        return result
    }
}

/// The on-device Apple Intelligence model (FoundationModels, macOS 27), one session per scan.
public struct SystemRedactionModel: RedactionModel {
    public init() {}

    public enum Failure: Error {
        case unavailable
    }

    public func spans(in text: String) async throws -> [RawRedactionSpan] {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: RedactionPrompt.instructions)
            let response = try await session.respond(to: RedactionPrompt.prompt(text), generating: GeneratedRedaction.self,
                                                     options: GenerationOptions(temperature: 0))
            return response.content.spans.map { RawRedactionSpan(text: $0.text, kind: $0.kind, reason: $0.reason) }
        }
        #endif
        throw Failure.unavailable
    }
}

#if canImport(FoundationModels)
@available(macOS 27, *)
@Generable
struct GeneratedRedaction {
    @Guide(description: "Personal data about people in the text. Empty when there is none.")
    var spans: [GeneratedSpan]
}

@available(macOS 27, *)
@Generable
struct GeneratedSpan {
    @Guide(description: "The exact text of the span, copied from the input.")
    var text: String
    @Guide(description: "What the span is.", .anyOf(["person name", "postal address", "other personal detail"]))
    var kind: String
    @Guide(description: "A short reason, at most 8 words.")
    var reason: String
}
#endif
