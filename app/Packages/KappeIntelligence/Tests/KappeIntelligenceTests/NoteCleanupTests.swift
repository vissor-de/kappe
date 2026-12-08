// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeIntelligence
import KappeCore
import Testing

private let plain = """
Shipping rates December
Parcel rates within Germany, valid from 1 December
2026.
Weight Price Delivery
Up to 2 kg 5,49 € 1 to 2 days
Up to 5 kg 6,99 € 1 to 2 days
• Tracking included for every parcel
• Prices include VAT
let total = price * 1.19
Source page: fennick.co/shipping
"""

private let structured = """
Shipping rates December

Parcel rates within Germany, valid from 1 December 2026.

| Weight | Price | Delivery |
|---|---|---|
| Up to 2 kg | 5,49 € | 1 to 2 days |
| Up to 5 kg | 6,99 € | 1 to 2 days |

- Tracking included for every parcel
- Prices include VAT

```swift
let total = price * 1.19
```

Source page: [fennick.co/shipping](https://fennick.co/shipping)
"""

@Suite struct NoteCleanupCheckTests {
    @Test func structureAloneIsAccepted() throws {
        try NoteCleanupCheck.verify(original: plain, cleaned: structured)
        let cleaned = try NoteCleaner.validate(RawNoteCleanup(title: "Shipping rates, December.", body: structured), original: plain)
        #expect(cleaned.title == "Shipping rates, December")
    }

    @Test func markdownIsStripped() {
        #expect(NoteCleanupCheck.words("## Rates\n| A | B |\n|:---|---:|\n- one\n1. two\n> three\n```swift\ncode()\n```\n**bold** [link](x.io)")
            == ["rates", "a", "b", "one", "two", "three", "code", "bold", "link", "x", "io"])
        #expect(NoteCleanupCheck.words("  Café — 12,50 €  ") == ["café", "12", "50"])
    }

    @Test func missingWordsAreRejected() {
        // A summary drops the table.
        let summary = "Parcel rates within Germany valid from 1 December 2026. Tracking included, prices include VAT. Source fennick.co/shipping"
        #expect(throws: NoteCleaner.Failure.self) {
            try NoteCleaner.validate(RawNoteCleanup(title: "Shipping rates", body: summary), original: plain)
        }
        do {
            try NoteCleanupCheck.verify(original: plain, cleaned: summary)
            Issue.record("expected a rejection")
        } catch let NoteCleanupCheck.Rejection.missingWords(ratio, sample) {
            #expect(ratio > NoteCleanupCheck.maxMissing && !sample.isEmpty)
        } catch {
            Issue.record("wrong rejection \(error)")
        }
    }

    @Test func addedWordsAreRejected() {
        let invented = structured + "\n\nExpress delivery is available on request for a small surcharge everywhere in Europe and beyond."
        do {
            try NoteCleanupCheck.verify(original: plain, cleaned: invented)
            Issue.record("expected a rejection")
        } catch let NoteCleanupCheck.Rejection.addedWords(ratio, _) {
            #expect(ratio > NoteCleanupCheck.maxAdded)
        } catch {
            Issue.record("wrong rejection \(error)")
        }
    }

    @Test func thresholdsAreThreeAndFivePercent() throws {
        let words = (1...100).map { "w\($0)" }
        let original = words.joined(separator: " ")
        // 3 of 100 missing: allowed; 4: not.
        try NoteCleanupCheck.verify(original: original, cleaned: words.dropLast(3).joined(separator: " "))
        #expect(throws: NoteCleanupCheck.Rejection.self) {
            try NoteCleanupCheck.verify(original: original, cleaned: words.dropLast(4).joined(separator: " "))
        }
        // 5 new: allowed; 6: not.
        try NoteCleanupCheck.verify(original: original, cleaned: original + " n1 n2 n3 n4 n5")
        #expect(throws: NoteCleanupCheck.Rejection.self) {
            try NoteCleanupCheck.verify(original: original, cleaned: original + " n1 n2 n3 n4 n5 n6")
        }
        #expect(throws: NoteCleanupCheck.Rejection.emptyOriginal) { try NoteCleanupCheck.verify(original: " - ", cleaned: "x") }
        #expect(throws: NoteCleanupCheck.Rejection.emptyBody) { try NoteCleanupCheck.verify(original: "x", cleaned: "```\n```") }
    }

    @Test func aTranslationIsRejected() {
        #expect(throws: NoteCleanupCheck.Rejection.self) {
            try NoteCleanupCheck.verify(original: "Paketpreise innerhalb Deutschlands gültig ab Dezember",
                                        cleaned: "Parcel rates within Germany valid from December")
        }
    }
}

@Suite struct NoteCleanupComposeTests {
    @Test func titleBecomesTheFirstHeading() {
        #expect(NoteCleaner.compose(title: "Shipping rates", body: "Parcel rates\n\n# Germany\n```\n# not a heading\n```")
            == "# Shipping rates\n\nParcel rates\n\n## Germany\n```\n# not a heading\n```")
        // A first heading that already says the title is kept as the only one.
        #expect(NoteCleaner.compose(title: "Shipping rates", body: "# Shipping Rates\n\nParcel rates")
            == "# Shipping rates\n\nParcel rates")
    }

    @Test func tidyRemovesAnOuterFenceAndBlankRuns() {
        #expect(NoteCleaner.tidy("```markdown\nA\n\n\n\nB  \n```") == "A\n\nB")
        #expect(NoteCleaner.tidy("```swift\na\n\n\nb\n```") == "```swift\na\n\n\nb\n```")
    }

    @Test func unusableTitleOrTooLongText() async {
        #expect(throws: NoteCleaner.Failure.noTitle("Rates")) {
            try NoteCleaner.validate(RawNoteCleanup(title: "Rates", body: plain), original: plain)
        }
        let long = String(repeating: "word ", count: 2000)
        await #expect(throws: NoteCleaner.Failure.tooLong(long.count)) {
            try await NoteCleaner.clean(NoteCleanupInput(text: long, appName: nil), model: MockCleanup())
        }
    }

    @Test func promptCarriesTheLinesAndApp() {
        let text = NoteCleanupPrompt.text(for: NoteCleanupInput(text: "a\nb", appName: "Brannow"), hasImage: true)
        #expect(text.contains("attached screenshot") && text.contains("App: Brannow") && text.contains("\"\"\"\na\nb\n\"\"\""))
        #expect(NoteCleanupPrompt.instructions.contains("Never add, summarise, translate"))
    }
}

/// Answers from a table, or fails; records what it was given.
private final class MockCleanup: NoteCleanupModel, @unchecked Sendable {
    var answers: [String: RawNoteCleanup] = [:]
    var delay: Duration = .zero
    let readsImages = true
    private let lock = NSLock()
    private var _calls: [(text: String, app: String?, hasImage: Bool)] = []
    var calls: [(text: String, app: String?, hasImage: Bool)] { lock.withLock { _calls } }

    func cleanUp(_ input: NoteCleanupInput) async throws -> RawNoteCleanup {
        lock.withLock { _calls.append((input.text, input.appName, input.image != nil)) }
        if delay > .zero { try await Task.sleep(for: delay) }
        guard let answer = answers[input.text] else { throw CancellationError() }
        return answer
    }
}

@Suite(.serialized) struct NoteCleanupQueueTests {
    private struct Fixture {
        let root: URL
        let store: CaptureStore
        let model = MockCleanup()
        let applied = Applied()

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-cleanup-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = CaptureStore(database: try IndexDatabase(url: root.appendingPathComponent("index.sqlite")))
        }

        /// A note as Keep as text wrote it (modified when created), with a capture and a real image.
        func kept(_ text: String, at seconds: Double, edited: Bool = false) async throws -> Note {
            let date = Date(timeIntervalSince1970: seconds)
            let name = "c\(Int(seconds)).png"
            let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            try ImageDownscale.pngData(ctx.makeImage()!)!.write(to: root.appendingPathComponent(name))
            let capture = Capture(fileName: name, relativePath: name, createdAt: date, width: 4, height: 4, scale: 1, sourceAppName: "Brannow")
            try await store.insert(capture)
            let note = Note(captureID: capture.id, relativePath: "c\(Int(seconds)).md", title: NoteFile.title(of: text), createdAt: date,
                            modifiedAt: edited ? date.addingTimeInterval(5) : date)
            try await store.insertNote(note, body: text)
            return try #require(try await store.note(id: note.id))
        }

        func queue(backfill: Bool = true) -> NoteCleanupQueue {
            let store = store, applied = applied
            return NoteCleanupQueue(store: store, model: model, folder: root, timeout: .seconds(2), retryDelay: .seconds(60),
                                    isEnabled: { true }, backfillAllowed: { backfill },
                                    apply: { note, original, cleaned in
                                        applied.add(note.id)
                                        guard (try? await store.needsCleanup(id: note.id)) == true,
                                              (try? await store.noteBody(id: note.id)) == original else { return false }
                                        try? await store.updateNote(id: note.id, title: cleaned.title, body: cleaned.body, modifiedAt: Date(),
                                                                    size: nil, mtime: nil, aiCleaned: true)
                                        return true
                                    })
        }
    }

    final class Applied: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [UUID] = []
        func add(_ id: UUID) { lock.withLock { ids.append(id) } }
        var all: [UUID] { lock.withLock { ids } }
    }

    @Test func backfillSelectsUneditedUncleanedNotesNewestFirst() async throws {
        let f = try Fixture()
        let old = try await f.kept("Old note text\nline two", at: 1_000)
        let new = try await f.kept("New note text\nline two", at: 3_000)
        let edited = try await f.kept("Edited note\nline two", at: 4_000, edited: true)
        let empty = try await f.kept("   ", at: 5_000)
        #expect(try await f.store.countNotesNeedingCleanup() == 2)
        #expect(try await f.store.nextNoteNeedingCleanup()?.id == new.id)
        #expect(try await f.store.nextNoteNeedingCleanup(excluding: [new.id])?.id == old.id)
        #expect(try await f.store.needsCleanup(id: edited.id) == false)
        #expect(try await f.store.needsCleanup(id: empty.id) == false)

        f.model.answers["New note text\nline two"] = RawNoteCleanup(title: "New note about text", body: "New note text line two")
        f.model.answers["Old note text\nline two"] = RawNoteCleanup(title: "Old note about text", body: "- Old note text\n- line two")
        let queue = f.queue()
        await queue.kick()
        await queue.idle()
        #expect(f.applied.all == [new.id, old.id])
        #expect(try await f.store.note(id: new.id)?.aiCleaned == true)
        #expect(try await f.store.note(id: new.id)?.title == "New note about text")
        #expect(try await f.store.noteBody(id: old.id) == "# Old note about text\n\n- Old note text\n- line two")
        #expect(try await f.store.note(id: edited.id)?.aiCleaned == false)
        #expect(try await f.store.countNotesNeedingCleanup() == 0)
        // The image and app went along.
        #expect(f.model.calls.allSatisfy { $0.hasImage && $0.app == "Brannow" })
    }

    @Test func aKeptNoteGoesFirstAndFailuresKeepThePlainText() async throws {
        let f = try Fixture()
        let older = try await f.kept("Older\nnote", at: 1_000)
        let fails = try await f.kept("Bad answer\nnote", at: 500)
        f.model.answers["Bad answer\nnote"] = RawNoteCleanup(title: "Something else entirely", body: "Completely different words here")
        f.model.answers["Older\nnote"] = RawNoteCleanup(title: "An older note here", body: "Older note")
        let queue = f.queue(backfill: false)
        await queue.noteKept(fails.id)
        await queue.idle()
        #expect(f.applied.all.isEmpty)   // rejected by the word check: nothing written
        #expect(await queue.failures == [fails.id])
        #expect(try await f.store.noteBody(id: fails.id) == "Bad answer\nnote")
        #expect(try await f.store.note(id: fails.id)?.aiCleaned == false)
        // No backfill while held (battery): the older note waits.
        #expect(try await f.store.note(id: older.id)?.aiCleaned == false)
    }

    @Test func cleanNowWorksOnEditedNotesWithoutWriting() async throws {
        let f = try Fixture()
        let edited = try await f.kept("Edited\nnote", at: 1_000, edited: true)
        f.model.answers["Typed\nnote"] = RawNoteCleanup(title: "A typed note here", body: "Typed note")
        let queue = f.queue(backfill: false)
        let cleaned = try await queue.cleanNow(edited, text: "Typed\nnote")
        #expect(cleaned == CleanedNote(title: "A typed note here", body: "# A typed note here\n\nTyped note"))
        #expect(try await f.store.noteBody(id: edited.id) == "Edited\nnote")
        await #expect(throws: (any Error).self) { try await queue.cleanNow(edited, text: "No answer") }
    }

    @Test func oneAtATime() async throws {
        let f = try Fixture()
        let a = try await f.kept("Alpha\nnote", at: 1_000)
        f.model.answers["Alpha\nnote"] = RawNoteCleanup(title: "The alpha note here", body: "Alpha note")
        f.model.answers["Beta\nnote"] = RawNoteCleanup(title: "The beta note here", body: "Beta note")
        f.model.delay = .milliseconds(150)
        let queue = f.queue()
        await queue.noteKept(a.id)
        try await Task.sleep(for: .milliseconds(30))
        let started = ContinuousClock.now
        _ = try await queue.cleanNow(a, text: "Beta\nnote")
        // The action waited for the note in progress: two model calls back to back.
        #expect(ContinuousClock.now - started >= .milliseconds(250))
        await queue.idle()
    }
}
