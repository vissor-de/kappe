// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
#if canImport(FoundationModels)
import FoundationModels
#endif

// Apple Intelligence clean-up of Text notes (Phase 11 step 2, docs/02-architecture.md "Text notes"):
// the recognised lines become Markdown with their structure restored and a short title. Nothing is
// added, summarised or translated; a word check rejects any result that drops or adds words.

/// What the clean-up gets for one note.
public struct NoteCleanupInput: @unchecked Sendable {   // CGImage is immutable
    /// The note's plain text: the recognised lines in reading order, with their line breaks.
    public var text: String
    public var appName: String?
    /// The source capture, 768 px on its long edge, when the model reads images.
    public var image: CGImage?

    public init(text: String, appName: String?, image: CGImage? = nil) {
        self.text = text
        self.appName = appName
        self.image = image
    }
}

/// Title and Markdown body as the model returned them.
public struct RawNoteCleanup: Sendable, Equatable {
    public var title: String
    public var body: String
    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// A checked clean-up, ready to write: `body` starts with "# title".
public struct CleanedNote: Sendable, Equatable {
    public let title: String
    public let body: String
    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// The model behind the clean-up. Replaced by a mock in tests: no test calls the model.
public protocol NoteCleanupModel: Sendable {
    var readsImages: Bool { get }
    func cleanUp(_ input: NoteCleanupInput) async throws -> RawNoteCleanup
}

// MARK: - Prompt

public enum NoteCleanupPrompt {
    /// Longer notes are kept as plain text: the on-device model's context holds the text twice
    /// (in and out) only up to about this length.
    public static let textLimit = 6000

    public static let instructions = """
        You turn text recognised from a screenshot into a tidy Markdown note.
        Keep every piece of information from the text, in the same order. Only restore its structure:
        - bulleted and numbered lists as Markdown lists;
        - tables as Markdown tables in pipe syntax with a header row;
        - code in fenced code blocks, with a language hint only if it is obvious;
        - headings only where the source clearly has them;
        - links as plain URLs, or as [text](url) only when the URL is visible in the text.
        Join lines that the recognition broke inside a sentence.
        Never add, summarise, translate, reword or invent anything. Do not add a title heading to the body.
        Title: 3 to 7 words in sentence case saying what the note is about, no quotes, no period at the end.
        """

    public static func text(for input: NoteCleanupInput, hasImage: Bool) -> String {
        var lines: [String] = []
        lines.append(hasImage
            ? "Clean up this text recognised from the attached screenshot."
            : "Clean up this text recognised from a screenshot.")
        lines.append("App: \(NamingPrompt.appName(input.appName))")
        lines.append("Text, in reading order, one recognised line per line:")
        lines.append("\"\"\"\n\(input.text)\n\"\"\"")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Safety check

/// Compares the words of the plain text and the cleaned body. Markdown syntax and white space do not
/// count; a body missing more than 3 % of the original words, or adding more than 5 % new ones, is rejected.
public enum NoteCleanupCheck {
    public static let maxMissing = 0.03
    public static let maxAdded = 0.05

    public enum Rejection: Error, Equatable, CustomStringConvertible {
        case emptyOriginal
        case emptyBody
        case missingWords(ratio: Double, sample: [String])
        case addedWords(ratio: Double, sample: [String])

        public var description: String {
            switch self {
            case .emptyOriginal: "the note has no words"
            case .emptyBody: "the cleaned body is empty"
            case let .missingWords(ratio, sample):
                "missing \(Int((ratio * 100).rounded())) % of the words (\(sample.joined(separator: ", ")))"
            case let .addedWords(ratio, sample):
                "added \(Int((ratio * 100).rounded())) % new words (\(sample.joined(separator: ", ")))"
            }
        }
    }

    /// Throws the reason the body cannot replace the original.
    public static func verify(original: String, cleaned: String) throws {
        let before = Set(words(original)), after = Set(words(cleaned))
        guard !before.isEmpty else { throw Rejection.emptyOriginal }
        guard !after.isEmpty else { throw Rejection.emptyBody }
        let missing = before.subtracting(after), added = after.subtracting(before)
        let missingRatio = Double(missing.count) / Double(before.count)
        let addedRatio = Double(added.count) / Double(before.count)
        if missingRatio > maxMissing { throw Rejection.missingWords(ratio: missingRatio, sample: Array(missing.sorted().prefix(5))) }
        if addedRatio > maxAdded { throw Rejection.addedWords(ratio: addedRatio, sample: Array(added.sorted().prefix(5))) }
    }

    /// The words of a text, lower case, without Markdown: fence lines (with their language hint), table
    /// rule lines, list and quote markers at line starts, and every non-letter, non-digit character.
    public static func words(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.lowercased().components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { continue }
            if line.hasPrefix("|"), line.allSatisfy({ "|-: ".contains($0) }) { continue }
            line = stripMarkers(line)
            let parts = line.split { !($0.isLetter || $0.isNumber) }
            out.append(contentsOf: parts.map(String.init))
        }
        return out
    }

    /// "- ", "* ", "+ ", "1. ", "1) ", "> ", "#", task boxes "[ ]" at the start of a line.
    static func stripMarkers(_ line: String) -> String {
        var s = Substring(line)
        var changed = true
        while changed {
            changed = false
            let before = s
            while s.first == "#" || s.first == ">" { s = s.dropFirst() }
            s = s.drop { $0 == " " }
            for marker in ["- ", "* ", "+ ", "• ", "[ ] ", "[x] "] where s.hasPrefix(marker) { s = s.dropFirst(marker.count) }
            let digits = s.prefix(while: \.isNumber)
            if !digits.isEmpty, digits.count < 4 {
                let rest = s.dropFirst(digits.count)
                if rest.hasPrefix(". ") || rest.hasPrefix(") ") { s = rest.dropFirst(2) }
            }
            changed = s != before
        }
        return String(s)
    }
}

// MARK: - Result

public enum NoteCleaner {
    public static let timeout: Duration = .seconds(30)

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case tooLong(Int)
        case noTitle(String)
        case rejected(NoteCleanupCheck.Rejection)

        public var description: String {
            switch self {
            case let .tooLong(count): "the text is too long (\(count) characters)"
            case let .noTitle(title): "unusable title “\(title)”"
            case let .rejected(reason): reason.description
            }
        }
    }

    /// Runs the model (30 s at most) and checks its output against `input.text`.
    public static func clean(_ input: NoteCleanupInput, model: any NoteCleanupModel,
                             timeout: Duration = NoteCleaner.timeout) async throws -> CleanedNote {
        guard input.text.count <= NoteCleanupPrompt.textLimit else { throw Failure.tooLong(input.text.count) }
        let raw = try await NamingQueue.withTimeout(timeout) { try await model.cleanUp(input) }
        return try validate(raw, original: input.text)
    }

    /// The safety check, then the title as the body's first heading.
    public static func validate(_ raw: RawNoteCleanup, original: String) throws -> CleanedNote {
        guard let title = NamingValidator.title(raw.title) else { throw Failure.noTitle(raw.title) }
        let body = tidy(raw.body)
        do {
            try NoteCleanupCheck.verify(original: original, cleaned: body)
        } catch let rejection as NoteCleanupCheck.Rejection {
            throw Failure.rejected(rejection)
        }
        return CleanedNote(title: title, body: compose(title: title, body: body))
    }

    /// Line endings, trailing spaces and blank runs tidied; an outer ```markdown fence the model wrapped
    /// the whole answer in is removed.
    static func tidy(_ body: String) -> String {
        var lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { line -> String in
                var l = line
                while l.last?.isWhitespace == true { l.removeLast() }
                return l
            }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        if let first = lines.first, ["```markdown", "```md"].contains(first.lowercased()), lines.last == "```", lines.count >= 2 {
            lines = Array(lines.dropFirst().dropLast())
        }
        var out: [String] = []
        var inFence = false
        for line in lines {
            if line.hasPrefix("```") { inFence.toggle() }
            if !inFence, line.isEmpty, out.last?.isEmpty == true { continue }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// "# title" first. A first heading that already says the title is kept; otherwise the title goes
    /// above the body and the body's own top-level headings become "## " (no words change).
    public static func compose(title: String, body: String) -> String {
        let lines = body.components(separatedBy: "\n")
        if let first = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), first.hasPrefix("# "),
           NoteCleanupCheck.words(first) == NoteCleanupCheck.words(title) {
            let rest = lines.drop { $0 != first }.dropFirst()
            return (["# \(title)"] + rest).joined(separator: "\n")
        }
        var inFence = false
        let demoted = lines.map { line -> String in
            if line.hasPrefix("```") { inFence.toggle() }
            return !inFence && line.hasPrefix("# ") ? "#" + line : line
        }
        return "# \(title)\n\n" + demoted.joined(separator: "\n")
    }
}

// MARK: - The on-device model

/// The on-device Apple Intelligence model (FoundationModels, macOS 27). One session per note.
public struct SystemNoteCleanupModel: NoteCleanupModel {
    public init() {}

    public var readsImages: Bool { SystemNamingModel().readsImages }

    public func cleanUp(_ input: NoteCleanupInput) async throws -> RawNoteCleanup {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            return try await Self.respond(input)
        }
        #endif
        throw SystemNamingModel.Failure.unavailable
    }

    #if canImport(FoundationModels)
    @available(macOS 27, *)
    private static func respond(_ input: NoteCleanupInput) async throws -> RawNoteCleanup {
        let model = SystemLanguageModel.default
        let session = LanguageModelSession(model: model, instructions: NoteCleanupPrompt.instructions)
        let options = GenerationOptions(temperature: 0)
        let image = model.capabilities.contains(.vision) ? input.image : nil
        let text = NoteCleanupPrompt.text(for: input, hasImage: image != nil)
        let response: LanguageModelSession.Response<GeneratedNote>
        if let image {
            response = try await session.respond(generating: GeneratedNote.self, options: options) {
                text
                Attachment(image)
            }
        } else {
            response = try await session.respond(to: text, generating: GeneratedNote.self, options: options)
        }
        return RawNoteCleanup(title: response.content.title, body: response.content.body)
    }
    #endif
}

#if canImport(FoundationModels)
@available(macOS 27, *)
@Generable
struct GeneratedNote {
    @Guide(description: "3 to 7 words in sentence case saying what the note is about. No quotes, no period at the end.")
    var title: String
    @Guide(description: "The whole text as Markdown: every word kept, in the same order; only lists, tables, code blocks, headings and links restored. No title heading.")
    var body: String
}
#endif
