// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import OSLog

/// Ask your library: retrieval with the index, then one answer from the on-device model.
/// Nothing leaves the Mac.
public enum LibraryAsk {
    /// Candidates sent to the model.
    public static let candidateLimit = 8

    public struct Result: Sendable, Equatable {
        public enum Outcome: Sendable, Equatable {
            /// The model answered; `captures` are the ones it used (possibly none).
            case answered
            /// The model failed or timed out; `captures` are the plain search results.
            case fallback
            /// Nothing in the library matched; the model was not asked.
            case nothingFound
        }

        public let outcome: Outcome
        public let answer: String?
        public let captures: [Capture]
    }

    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")

    /// `includeText`: text recognition is on (off: only titles, descriptions, notes and app names are used).
    public static func ask(_ question: String, store: CaptureStore, model: any AskModel, includeText: Bool,
                           now: Date = Date(), calendar: Calendar = .current, timeout: Duration = .seconds(20)) async -> Result {
        let started = ContinuousClock.now
        let apps = (try? await store.appNames()) ?? []
        let query = AskQuery.parse(question, appNames: apps, now: now, calendar: calendar)
        let found: [Capture]
        if query.isEmpty {
            found = []
        } else {
            found = (try? await store.askCandidates(match: query.match, from: query.from, to: query.to, apps: query.apps,
                                                    includeText: includeText, limit: candidateLimit)) ?? []
        }
        guard !found.isEmpty else {
            log.info("Ask: no candidates (\(query.keywords.count) keyword(s))")
            return Result(outcome: .nothingFound, answer: nil, captures: [])
        }
        var candidates: [AskCandidate] = []
        for (i, capture) in found.enumerated() {
            // A Text note is the user's own copy of the text: it is used before the recognised text.
            var text = ""
            if let note = try? await store.note(forCapture: capture.id), let body = try? await store.noteBody(id: note.id) {
                text = body
            } else if includeText {
                text = (try? await store.text(for: capture.id)) ?? ""
            }
            candidates.append(AskCandidate(number: i + 1, capture: capture, text: text))
        }
        let packed = AskPrompt.pack(candidates, timeZone: calendar.timeZone)
        do {
            let raw = try await NamingQueue.withTimeout(timeout) { try await model.answer(question: question, candidates: packed) }
            let (answer, numbers) = try AskPrompt.validate(raw, candidateCount: candidates.count)
            let used = numbers.map { candidates[$0 - 1].capture }
            log.info("Ask: answered from \(used.count) of \(candidates.count) candidate(s) in \(Int(NamingQueue.seconds(ContinuousClock.now - started) * 1000)) ms")
            return Result(outcome: .answered, answer: answer, captures: used)
        } catch {
            log.error("Ask: no answer after \(Int(NamingQueue.seconds(ContinuousClock.now - started) * 1000)) ms: \(error.logSummary, privacy: .public)")
            return Result(outcome: .fallback, answer: nil, captures: found)
        }
    }
}
