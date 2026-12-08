// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// One capture offered to the model, numbered from 1 (the id the model answers with).
public struct AskCandidate: Sendable, Equatable {
    public let number: Int
    public let capture: Capture
    /// The Text note body when the capture has one, else the recognised text (empty when recognition is off).
    public let text: String

    public init(number: Int, capture: Capture, text: String) {
        self.number = number
        self.capture = capture
        self.text = text
    }
}

/// The model's answer before `AskPrompt.validate`.
public struct RawAnswer: Sendable, Equatable {
    public var answer: String
    public var ids: [Int]

    public init(answer: String, ids: [Int]) {
        self.answer = answer
        self.ids = ids
    }
}

/// Answers a question from packed candidates. Replaced by a mock in tests.
public protocol AskModel: Sendable {
    func answer(question: String, candidates: String) async throws -> RawAnswer
}

public enum AskPrompt {
    /// Characters of recognised text per candidate.
    public static let textLimit = 600
    public static let maxSentences = 3

    public static let instructions = """
        You answer questions about the user's own screenshots on their Mac, using only the candidate captures given.
        Answer in plain text, at most 3 sentences. Use only facts that appear in the candidates. Never invent names, \
        numbers, dates or facts.
        In ids, list the id numbers of the candidates your answer uses, best match first.
        If the candidates do not contain the answer, say so plainly, suggest searching the Library with other words, \
        and return no ids.
        """

    /// The candidates as the model sees them: id, time, app, title, description and the first 600 characters of text.
    public static func pack(_ candidates: [AskCandidate], timeZone: TimeZone = .current) -> String {
        candidates.map { c in
            var lines = ["id: \(c.number)"]
            lines.append("time: \(NamingPrompt.time(c.capture.createdAt, timeZone: timeZone))")
            lines.append("app: \(NamingPrompt.appName(c.capture.sourceAppName))")
            lines.append("title: \(oneLine(c.capture.displayTitle) ?? "none")")
            if let d = oneLine(c.capture.aiDescription) { lines.append("description: \(d)") }
            let text = NamingPrompt.truncated(c.text, limit: textLimit)
            if !text.isEmpty { lines.append("text:\n\"\"\"\n\(text)\n\"\"\"") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    public static func prompt(question: String, candidates: String) -> String {
        "Question: \(question.trimmingCharacters(in: .whitespacesAndNewlines))\n\nCandidate captures:\n\n\(candidates)"
    }

    public enum Failure: Error, Equatable {
        case emptyAnswer
    }

    /// The answer cut to 3 sentences on one line; ids kept only when they name a candidate, once each, in order.
    public static func validate(_ raw: RawAnswer, candidateCount: Int) throws -> (answer: String, numbers: [Int]) {
        let text = NamingValidator.collapse(raw.answer.replacingOccurrences(of: "\n", with: " "))
        let sentences = NamingValidator.splitSentences(text).prefix(maxSentences)
        let answer = sentences.joined(separator: " ")
        guard !answer.isEmpty else { throw Failure.emptyAnswer }
        var numbers: [Int] = []
        for id in raw.ids where (1...max(candidateCount, 1)).contains(id) && candidateCount > 0 && !numbers.contains(id) {
            numbers.append(id)
        }
        return (answer, numbers)
    }

    static func oneLine(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return NamingValidator.collapse(text.replacingOccurrences(of: "\n", with: " "))
    }
}

/// The on-device model (FoundationModels, macOS 27). A new session per question.
public struct SystemAskModel: AskModel {
    public init() {}

    public func answer(question: String, candidates: String) async throws -> RawAnswer {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            let session = LanguageModelSession(instructions: AskPrompt.instructions)
            let response = try await session.respond(to: AskPrompt.prompt(question: question, candidates: candidates),
                                                     generating: GeneratedAnswer.self,
                                                     options: GenerationOptions(temperature: 0.1))
            return RawAnswer(answer: response.content.answer, ids: response.content.ids)
        }
        #endif
        throw SystemNamingModel.Failure.unavailable
    }
}

#if canImport(FoundationModels)
@available(macOS 27, *)
@Generable
struct GeneratedAnswer {
    @Guide(description: "The answer in plain text, at most 3 sentences, using only facts in the candidates. If they do not contain it, say so and suggest a search.")
    var answer: String
    @Guide(description: "The id numbers of the candidates the answer uses, best match first. Empty when none do.")
    var ids: [Int]
}
#endif
