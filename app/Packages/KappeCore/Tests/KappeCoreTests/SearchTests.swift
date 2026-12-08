// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import KappeCore
import Testing

private func tempStore() throws -> CaptureStore {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-search-\(UUID().uuidString).sqlite")
    return CaptureStore(database: try IndexDatabase(url: url))
}

private func capture(_ name: String, at seconds: Double, app: String? = nil, title: String? = nil, note: String? = nil) -> Capture {
    Capture(fileName: "\(name).png", relativePath: "2026/12/\(name).png", createdAt: Date(timeIntervalSince1970: seconds),
            width: 10, height: 10, scale: 2, sourceAppName: app, title: title, note: note)
}

@Suite struct FTSQueryTests {
    @Test func lastWordIsAPrefix() {
        #expect(FTSQuery.make("invo") == "\"invo\"*")
        #expect(FTSQuery.make("billing invo") == "\"billing\" \"invo\"*")
        #expect(FTSQuery.make("invoice ") == "\"invoice\"")
        #expect(FTSQuery.make("  ") == nil)
        #expect(FTSQuery.make("\"OR (x") == "\"OR\" \"x\"*")   // FTS syntax is inert
    }
}

@Suite struct SearchTests {
    @Test func prefixMatchInRecognisedText() async throws {
        let store = try tempStore()
        let a = capture("a", at: 1), b = capture("b", at: 2)
        try await store.insert(a)
        try await store.insert(b)
        try await store.setRecognizedText(id: a.id, "We could not load your invoices. Error 500")
        try await store.setRecognizedText(id: b.id, "Nothing to see")
        let hits = try await store.search("invo")
        #expect(hits.map(\.id) == [a.id])
        #expect(hits[0].snippet?.contains("\(SearchHit.markStart)invoices\(SearchHit.markEnd)") == true)
    }

    @Test func diacriticsInsensitiveBothWays() async throws {
        let store = try tempStore()
        let a = capture("a", at: 1), b = capture("b", at: 2)
        try await store.insert(a)
        try await store.insert(b)
        try await store.setRecognizedText(id: a.id, "Birkenallee 14, München")
        try await store.setRecognizedText(id: b.id, "Cafe Zurich")
        #expect(try await store.search("munchen").map(\.id) == [a.id])
        #expect(try await store.search("café zür").map(\.id) == [b.id])
    }

    @Test func titleNoteAppAndFileNameHits() async throws {
        let store = try tempStore()
        let titled = capture("x1", at: 1, title: "Checkout flow, step 3")
        let noted = capture("x2", at: 2, note: "Ask Lena about the VAT line")
        let app = capture("x3", at: 3, app: "Fennick")
        let file = capture("Kappe 2026-12-07 at 11.05.32", at: 4)
        for c in [titled, noted, app, file] { try await store.insert(c) }
        #expect(try await store.search("checkout").map(\.id) == [titled.id])
        #expect(try await store.search("lena").map(\.id) == [noted.id])
        #expect(try await store.search("fen").map(\.id) == [app.id])
        #expect(try await store.search("2026 12 07").map(\.id) == [file.id])
        #expect(try await store.search("lena").first?.matchedText == false)
        // A note edited later is found by its new words only.
        try await store.setNote(id: noted.id, "Shipping address")
        #expect(try await store.search("lena").isEmpty)
        #expect(try await store.search("shipping").map(\.id) == [noted.id])
    }

    @Test func deletedRowsExcludedAndNewestFirst() async throws {
        let store = try tempStore()
        let old = capture("o", at: 1), new = capture("n", at: 2), gone = capture("g", at: 3)
        for c in [old, new, gone] {
            try await store.insert(c)
            try await store.setRecognizedText(id: c.id, "invoice")
        }
        try await store.markDeleted(id: gone.id)
        #expect(try await store.search("invoice").map(\.id) == [new.id, old.id])
    }

    @Test func textAndMetadataMatchIsOneHitWithSnippet() async throws {
        let store = try tempStore()
        let a = capture("a", at: 1, title: "Invoice page")
        try await store.insert(a)
        try await store.setRecognizedText(id: a.id, "Invoice total")
        let hits = try await store.search("invoice")
        #expect(hits.count == 1)
        #expect(hits[0].matchedText)
    }
}

@Suite struct RecognitionStateTests {
    @Test func pendingNewestFirstThenDoneOrFailedWithOneRetry() async throws {
        let store = try tempStore()
        let a = capture("a", at: 1), b = capture("b", at: 2)
        try await store.insert(a)
        try await store.insert(b)
        #expect(try await store.nextPendingText()?.id == b.id)
        try await store.setRecognizedText(id: b.id, "hello")
        #expect(try await store.text(for: b.id) == "hello")
        try await store.markTextFailed(id: a.id)
        #expect(try await store.nextPendingText() == nil)
        #expect(try await store.retryFailedText() == 1)        // next launch: one more try
        #expect(try await store.nextPendingText()?.id == a.id)
        try await store.markTextFailed(id: a.id)
        #expect(try await store.retryFailedText() == 0)        // failed twice: stays failed
    }

    @Test func savingOverADeletedPathReplacesTheRow() async throws {
        let store = try tempStore()
        let old = capture("same", at: 1)
        try await store.insert(old)
        try await store.markDeleted(id: old.id)
        let new = capture("same", at: 2)
        try await store.insert(new)
        #expect(try await store.capture(id: old.id) == nil)
        #expect(try await store.capture(id: new.id) != nil)
    }
}

@Suite struct AttributeTests {
    @Test func roundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-xattr-\(UUID().uuidString).png")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(CaptureAttributes.read(from: url) == .init(starred: false, note: nil))
        CaptureAttributes.write(.init(starred: true, note: "Größe prüfen ✓"), to: url)
        #expect(CaptureAttributes.read(from: url) == .init(starred: true, note: "Größe prüfen ✓"))
        CaptureAttributes.write(.init(starred: false, note: "  "), to: url)
        #expect(CaptureAttributes.read(from: url) == .init(starred: false, note: nil))
    }
}

@Suite struct LibrarySearchMatchTests {
    /// The Library's search (no snippets) finds what `search` finds, in the same order, and its per-tile
    /// snippets are the same as `search`'s.
    @Test func matchesAndSnippetsAgreeWithSearch() async throws {
        let store = try tempStore()
        let text = capture("text", at: 1), meta = capture("meta", at: 2, title: "Invoice from April"),
            both = capture("both", at: 3, app: "Invoices"), none = capture("none", at: 4), noted = capture("noted", at: 5)
        for c in [text, meta, both, none, noted] { try await store.insert(c) }
        try await store.setRecognizedText(id: text.id, "Your invoice is ready")
        try await store.setRecognizedText(id: both.id, "Invoice 42 total")
        try await store.setRecognizedText(id: none.id, "Nothing here")
        let note = Note(captureID: noted.id, relativePath: "2026/12/noted.md", title: "Kept", createdAt: noted.createdAt)
        try await store.insertNote(note, body: "# Kept\n\nThe invoice for March")

        let full = try await store.search("invoi")
        let fast = try await store.searchMatches("invoi")
        #expect(fast.map(\.id) == full.map(\.id))
        #expect(fast.map(\.id) == [noted.id, both.id, meta.id, text.id])
        #expect(fast.map(\.matchedText) == full.map(\.matchedText))
        #expect(fast.allSatisfy { $0.snippet == nil })

        let snippets = try await store.snippets("invoi", for: fast.map(\.id))
        for hit in full { #expect(snippets[hit.id] == hit.snippet) }
        #expect(try await store.searchMatches("  ").isEmpty)
    }
}
