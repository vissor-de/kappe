// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import KappeCore
@testable import KappeIntelligence
import Testing

private let berlin: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    c.firstWeekday = 2   // Monday
    return c
}()
/// Monday 2026-12-07 20:00 in Berlin.
private let now = berlin.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 20))!

private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
    berlin.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}

@Suite struct AskQueryTests {
    @Test func stopWordsAndPrefix() {
        let q = AskQuery.parse("What was the error from the billing page?", appNames: [], now: now, calendar: berlin)
        #expect(q.keywords == ["error", "billing", "page"])
        #expect(q.match == "\"error\" OR \"billing\" OR \"page\"*")
        #expect(q.from == nil && q.apps.isEmpty)
        #expect(AskQuery.parse("show me the screenshot", appNames: [], now: now, calendar: berlin).match == nil)
        #expect(AskQuery.parse("code 7 in a b", appNames: [], now: now, calendar: berlin).keywords == ["code", "7"])
    }

    @Test func timeWordsInTheUsersTimeZone() {
        let today = AskQuery.parse("invoice today", appNames: [], now: now, calendar: berlin)
        #expect(today.keywords == ["invoice"])
        #expect(today.from == day(2026, 12, 7) && today.to == day(2026, 12, 8))
        let yesterday = AskQuery.parse("yesterday's build log", appNames: [], now: now, calendar: berlin)
        #expect(yesterday.from == day(2026, 12, 6) && yesterday.to == day(2026, 12, 7))
        #expect(yesterday.keywords == ["build", "log"])
        let lastWeek = AskQuery.parse("the error from the billing page last week", appNames: [], now: now, calendar: berlin)
        #expect(lastWeek.from == day(2026, 11, 30) && lastWeek.to == day(2026, 12, 7))
        #expect(lastWeek.keywords == ["error", "billing", "page"])
        let thisMonth = AskQuery.parse("receipts this month", appNames: [], now: now, calendar: berlin)
        #expect(thisMonth.from == day(2026, 12, 1) && thisMonth.to == day(2027, 1, 1))
        let december = AskQuery.parse("flight in December", appNames: [], now: now, calendar: berlin)
        #expect(december.from == day(2026, 12, 1) && december.keywords == ["flight"])
        let march = AskQuery.parse("tax form march", appNames: [], now: now, calendar: berlin)
        #expect(march.from == day(2026, 3, 1) && march.to == day(2026, 4, 1))
        let january = AskQuery.parse("in jan", appNames: [], now: now, calendar: berlin)
        #expect(january.from == day(2026, 1, 1))
        // "may" is only a month after "in".
        #expect(AskQuery.parse("what may help", appNames: [], now: now, calendar: berlin).from == nil)
        #expect(AskQuery.parse("notes in May", appNames: [], now: now, calendar: berlin).from == day(2026, 5, 1))
    }

    @Test func appNames() {
        let apps = ["Brannow", "Pellith Studio Code", "Code", "Skelda"]
        let q = AskQuery.parse("the stack trace in pellith studio code", appNames: apps, now: now, calendar: berlin)
        #expect(q.apps == ["Pellith Studio Code"])
        #expect(q.keywords == ["stack", "trace"])
        let both = AskQuery.parse("Skelda thread about Brannow crash", appNames: apps, now: now, calendar: berlin)
        #expect(Set(both.apps) == ["Skelda", "Brannow"])
        #expect(both.keywords == ["thread", "crash"])
        #expect(AskQuery.parse("brannows", appNames: apps, now: now, calendar: berlin).apps.isEmpty)
    }
}

@Suite struct AskPromptTests {
    private func capture(_ title: String?, app: String? = "Brannow", description: String? = nil) -> Capture {
        Capture(fileName: "a.png", relativePath: "a.png", createdAt: day(2026, 12, 3, 10), width: 1, height: 1, scale: 1,
                sourceAppName: app, aiTitle: title, aiDescription: description)
    }

    @Test func packingAndTruncation() {
        let long = String(repeating: "x", count: 1000) + "END"
        let packed = AskPrompt.pack([
            AskCandidate(number: 1, capture: capture("Billing error page", description: "An error page.\nError 500."), text: long),
            AskCandidate(number: 2, capture: capture(nil, app: nil), text: ""),
        ], timeZone: berlin.timeZone)
        #expect(packed.contains("id: 1\ntime: 2026-12-03 10:00 (Thursday)\napp: Brannow\ntitle: Billing error page\ndescription: An error page. Error 500.\ntext:"))
        #expect(packed.contains(String(repeating: "x", count: 600) + "\n\"\"\""))
        #expect(!packed.contains("xEND") && !packed.contains(String(repeating: "x", count: 601)))
        #expect(packed.contains("id: 2\ntime: 2026-12-03 10:00 (Thursday)\napp: unknown\ntitle: none"))
        #expect(!packed.hasSuffix("text:"))
    }

    @Test func idsOutsideTheCandidatesAreDropped() throws {
        let r = try AskPrompt.validate(RawAnswer(answer: "It was Error 500.", ids: [3, 9, 0, 3, -1, 1]), candidateCount: 3)
        #expect(r.numbers == [3, 1])
        #expect(try AskPrompt.validate(RawAnswer(answer: "None.", ids: [1]), candidateCount: 0).numbers.isEmpty)
    }

    @Test func answerIsCutToThreeSentences() throws {
        let r = try AskPrompt.validate(RawAnswer(answer: "One.\nTwo. Three! Four?", ids: []), candidateCount: 2)
        #expect(r.answer == "One. Two. Three!")
        #expect(throws: AskPrompt.Failure.emptyAnswer) { try AskPrompt.validate(RawAnswer(answer: "  ", ids: [1]), candidateCount: 1) }
    }

    @Test func instructionsForbidInventing() {
        #expect(AskPrompt.instructions.contains("Never invent"))
        #expect(AskPrompt.instructions.contains("say so plainly"))
    }
}

/// Never calls a real model.
private final class MockAsk: AskModel, @unchecked Sendable {
    private let lock = NSLock()
    private var _received: [String] = []
    var result: Result<RawAnswer, Error>
    var delay: Duration = .zero

    init(_ result: Result<RawAnswer, Error>) { self.result = result }
    var received: [String] { lock.withLock { _received } }

    func answer(question: String, candidates: String) async throws -> RawAnswer {
        lock.withLock { _received.append(candidates) }
        if delay > .zero { try await Task.sleep(for: delay) }
        return try result.get()
    }
}

private struct Boom: Error {}

@Suite struct LibraryAskTests {
    /// Billing error in Brannow (Dec 3), billing thread in Skelda (Dec 3), recipe in Brannow (Nov 2), deleted billing (Dec 4).
    private func library() async throws -> (CaptureStore, [Capture], IndexDatabase) {
        let db = try IndexDatabase(url: tempDirectory().appendingPathComponent("index.sqlite"))
        let store = CaptureStore(database: db)
        func make(_ name: String, _ date: Date, _ app: String, _ text: String, ai: String? = nil) async throws -> Capture {
            let c = Capture(fileName: name, relativePath: name, createdAt: date, width: 1, height: 1, scale: 1, sourceAppName: app)
            try await store.insert(c)
            try await store.setRecognizedText(id: c.id, text)
            if let ai { try await store.setNaming(id: c.id, title: ai, description: "\(ai).", modelVersion: "t") }
            return c
        }
        let a = try await make("a.png", day(2026, 12, 3, 10), "Brannow", "Something went wrong. Error 500 billing invoices")
        let b = try await make("b.png", day(2026, 12, 3, 11), "Skelda", "Invoices failing to load", ai: "Billing error thread")
        let c = try await make("c.png", day(2026, 11, 2, 9), "Brannow", "Pasta recipe with tomatoes")
        let d = try await make("d.png", day(2026, 12, 4, 9), "Brannow", "billing billing billing")
        try await store.markDeleted(id: d.id)
        return (store, [a, b, c, d], db)
    }

    @Test func answeredShowsOnlyReferencedCaptures() async throws {
        let (store, caps, _) = try await library()
        let mock = MockAsk(.success(RawAnswer(answer: "Brannow showed Error 500 on the billing page.", ids: [2, 7])))
        let result = await LibraryAsk.ask("billing error last week", store: store, model: mock, includeText: true, now: now, calendar: berlin)
        #expect(result.outcome == .answered)
        #expect(result.answer == "Brannow showed Error 500 on the billing page.")
        #expect(mock.received.count == 1)
        // Both December captures were candidates; id 2 is the second by rank. The deleted one never shows.
        #expect(result.captures.count == 1)
        #expect(Set([caps[0].id, caps[1].id]).contains(result.captures[0].id))
        #expect(!mock.received[0].contains("billing billing"))
        #expect(!mock.received[0].contains("Pasta"))
    }

    @Test func appFilterAndTextSwitch() async throws {
        let (store, caps, _) = try await library()
        let mock = MockAsk(.success(RawAnswer(answer: "Found it.", ids: [1])))
        let slack = await LibraryAsk.ask("invoices in slack", store: store, model: mock, includeText: true, now: now, calendar: berlin)
        #expect(slack.captures.map(\.id) == [caps[1].id])
        // Text recognition off: the Brannow capture's text is not searched, and no text goes to the model.
        let off = await LibraryAsk.ask("went wrong", store: store, model: mock, includeText: false, now: now, calendar: berlin)
        #expect(off.outcome == .nothingFound)
        let titles = await LibraryAsk.ask("billing thread", store: store, model: mock, includeText: false, now: now, calendar: berlin)
        #expect(titles.captures.map(\.id) == [caps[1].id], "\(titles)")
        #expect(!(mock.received.last ?? "").contains("text:"))
    }

    @Test func fallbackOnFailureAndTimeout() async throws {
        let (store, caps, _) = try await library()
        let failing = MockAsk(.failure(Boom()))
        let failed = await LibraryAsk.ask("billing", store: store, model: failing, includeText: true, now: now, calendar: berlin)
        #expect(failed.outcome == .fallback && failed.answer == nil)
        #expect(Set(failed.captures.map(\.id)) == [caps[0].id, caps[1].id])
        let slow = MockAsk(.success(RawAnswer(answer: "Late.", ids: [1])))
        slow.delay = .seconds(5)
        let timedOut = await LibraryAsk.ask("billing", store: store, model: slow, includeText: true, now: now, calendar: berlin,
                                            timeout: .milliseconds(50))
        #expect(timedOut.outcome == .fallback && timedOut.captures.count == 2)
        let empty = MockAsk(.success(RawAnswer(answer: " ", ids: [1])))
        #expect(await LibraryAsk.ask("billing", store: store, model: empty, includeText: true, now: now, calendar: berlin).outcome == .fallback)
    }

    @Test func nothingFoundSkipsTheModel() async throws {
        let (store, _, _) = try await library()
        let mock = MockAsk(.success(RawAnswer(answer: "x.", ids: [1])))
        #expect(await LibraryAsk.ask("kubernetes", store: store, model: mock, includeText: true, now: now, calendar: berlin).outcome == .nothingFound)
        #expect(await LibraryAsk.ask("what is it", store: store, model: mock, includeText: true, now: now, calendar: berlin).outcome == .nothingFound)
        #expect(mock.received.isEmpty)
    }

    @Test func timeOnlyQuestionTakesNewestInRange() async throws {
        let (store, caps, _) = try await library()
        let mock = MockAsk(.success(RawAnswer(answer: "Two captures.", ids: [1, 2])))
        let result = await LibraryAsk.ask("what did I capture in November", store: store, model: mock, includeText: true, now: now, calendar: berlin)
        #expect(result.captures.map(\.id) == [caps[2].id])
    }

    @Test func rankThenNewest() async throws {
        let (store, _, _) = try await library()
        let rows = try await store.askCandidates(match: "\"invoices\"", includeText: true)
        #expect(rows.count == 2)
        // Equal-ish matches: both found; ordering is by rank, then newest.
        let none = try await store.askCandidates(match: nil, from: day(2026, 12, 1), to: day(2026, 12, 8), includeText: true)
        #expect(none.map(\.fileName) == ["b.png", "a.png"])
    }
}
