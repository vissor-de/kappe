// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import KappeCore

@Suite struct NoteFileTests {
    @Test func titleIsTheFirstHeadingElseTheFirstLine() {
        #expect(NoteFile.title(of: "Intro line\n\n# Shipping rates, December\n\nBody") == "Shipping rates, December")
        #expect(NoteFile.title(of: "\n\n  Wi-Fi, studio  \nNetwork Studio-5G") == "Wi-Fi, studio")
        // "## " is not the title heading; "#tag" is not a heading.
        #expect(NoteFile.title(of: "## Section\nText") == "## Section")
        #expect(NoteFile.title(of: "#tag\nText") == "#tag")
        #expect(NoteFile.title(of: "") == "")
        #expect(NoteFile.title(of: "   \n\n") == "")
        let long = String(repeating: "a", count: 200)
        let cut = NoteFile.title(of: long)
        #expect(cut.count == NoteFile.maxTitleLength && cut.hasSuffix("…"))
    }

    @Test func previewIsTheLineAfterTheTitle() {
        #expect(NoteFile.preview(of: "# Shipping rates\n\nParcel rates within Germany\n\n| A | B |") == "Parcel rates within Germany")
        #expect(NoteFile.preview(of: "Release checklist\n- Notarize, appcast, tag, announce") == "Notarize, appcast, tag, announce")
        #expect(NoteFile.preview(of: "Title\n| Weight | Price |") == "Weight, Price")
        #expect(NoteFile.preview(of: "Only a title") == "")
        #expect(NoteFile.preview(of: "Title\n## Section two") == "Section two")
        #expect(NoteFile.preview(of: "Title\n12. Twelfth") == "Twelfth")
    }

    @Test func plainTextDropsMarkdown() {
        let body = "# Shipping rates\n\nParcel rates\n\n| Weight | Price |\n|---|---|\n| 2 kg | 5,49 € |\n\n- Tracking included"
        #expect(NoteFile.plainText(of: body) == "Shipping rates\n\nParcel rates\n\nWeight, Price\n2 kg, 5,49 €\n\nTracking included")
    }

    @Test func fileSitsNextToTheImage() {
        #expect(NoteFile.relativePath(forImage: "2026/12/Kappe 2026-12-07 at 11.05.32.png") == "2026/12/Kappe 2026-12-07 at 11.05.32.md")
        #expect(NoteFile.relativePath(forImage: "Checkout.v2.jpeg") == "Checkout.v2.md")
        #expect(NoteFile.relativePath(forImage: "noextension") == "noextension.md")
        #expect(NoteFile.isNote("a/b.md") && NoteFile.isNote("B.MD") && !NoteFile.isNote("b.png") && !NoteFile.isNote("md"))
        let note = Note(captureID: nil, relativePath: "2026/x.md", root: "/Volumes/Archive", title: "", createdAt: Date())
        #expect(note.fileURL(saveFolder: URL(fileURLWithPath: "/Users/me/Kappe")).path == "/Volumes/Archive/2026/x.md")
        #expect(note.displayTitle == "Untitled")
    }

    @Test func formatAndParseRoundTrip() throws {
        let capture = UUID(uuidString: "6F1C2D3E-1111-4222-8333-944455566677")!
        let created = Date(timeIntervalSince1970: 1_796_637_932)
        let meta = NoteFile.Meta(capture: capture, app: "Brannow: Tabs", created: created, title: "Shipping \"rates\", December")
        let body = "# Shipping \"rates\", December\n\nParcel rates\n---\nafter a rule"
        let text = NoteFile.format(body: body, meta: meta)
        #expect(text.hasPrefix("---\ncapture: 6f1c2d3e-1111-4222-8333-944455566677\napp: \"Brannow: Tabs\"\ncreated: 2026-12-07T10:05:32Z\n"
            + "title: \"Shipping \\\"rates\\\", December\"\n---\n\n# Shipping"))
        #expect(text.hasSuffix("after a rule\n"))
        let parsed = NoteFile.parse(text)
        #expect(parsed.meta == meta)
        #expect(parsed.body == body)
    }

    @Test func plainValuesAreNotQuoted() {
        let text = NoteFile.format(body: "Wi-Fi", meta: NoteFile.Meta(app: "Brannow", title: "Wi-Fi"))
        #expect(text == "---\napp: Brannow\ntitle: Wi-Fi\n---\n\nWi-Fi\n")
    }

    @Test func fileWithoutFrontMatterIsAllBody() {
        let parsed = NoteFile.parse("# Written in another app\r\nLine two")
        #expect(parsed.meta == NoteFile.Meta())
        #expect(parsed.body == "# Written in another app\nLine two")
        // An unclosed block is not front matter.
        #expect(NoteFile.parse("---\ntitle: x\nno end").body == "---\ntitle: x\nno end")
        // Single quotes and unknown keys.
        let other = NoteFile.parse("---\ntitle: 'It''s here'\ntags: [a]\n---\nBody")
        #expect(other.meta.title == "It's here" && other.body == "Body")
    }
}

@Suite struct NoteIndexTests {
    private func store() throws -> CaptureStore { CaptureStore(database: try makeDatabase()) }

    @Test func migrationCreatesNotesAndTheirIndex() async throws {
        let db = try makeDatabase()
        try await db.writer.read { db in
            #expect(try db.columns(in: "notes").map(\.name) == [
                "id", "capture_id", "relative_path", "root", "title", "created_at", "modified_at", "deleted_at", "ai_cleaned",
                "file_size", "file_mtime", "user_edited",
            ])
            #expect(try db.tableExists("notes_fts"))
            let sql = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name = 'notes_fts'") ?? ""
            #expect(sql.contains("unicode61 remove_diacritics 2"))
            #expect(try db.indexes(on: "notes").map(\.name).contains("notes_capture_id"))
        }
    }

    @Test func insertReadUpdateDelete() async throws {
        let store = try store()
        let capture = sampleCapture(Date(timeIntervalSince1970: 1_796_637_932))
        try await store.insert(capture)
        let note = Note(captureID: capture.id, relativePath: NoteFile.relativePath(forImage: capture.relativePath),
                        title: "Shipping rates", createdAt: capture.createdAt)
        try await store.insertNote(note, body: "# Shipping rates\nParcel rates within Germany")
        #expect(try await store.note(id: note.id) == note)
        #expect(try await store.note(forCapture: capture.id)?.id == note.id)
        #expect(try await store.noteBody(id: note.id) == "# Shipping rates\nParcel rates within Germany")
        #expect(try await store.noteCount() == 1)

        let summaries = try await store.noteSummaries()
        #expect(summaries.map(\.preview) == ["Parcel rates within Germany"])
        #expect(summaries.first?.appName == "Sample App")

        try await store.updateNote(id: note.id, title: "Rates", body: "# Rates\nNew", modifiedAt: capture.createdAt.addingTimeInterval(5),
                                   size: 12, mtime: 3)
        #expect(try await store.note(id: note.id)?.title == "Rates")
        #expect(try await store.noteBody(id: note.id) == "# Rates\nNew")
        #expect(try await store.searchNotes("germany").isEmpty)

        try await store.markNoteDeleted(id: note.id)
        #expect(try await store.note(forCapture: capture.id) == nil)
        #expect(try await store.noteCount() == 0)
        #expect(try await store.notes(limit: 10).isEmpty)
        #expect(try await store.searchNotes("rates").isEmpty)
        await #expect(throws: (any Error).self) {
            try await store.updateNote(id: UUID(), title: "", body: "", modifiedAt: Date(), size: nil, mtime: nil)
        }
    }

    @Test func aNoteForTheSamePathReplacesADeletedOne() async throws {
        let store = try store()
        let old = Note(captureID: nil, relativePath: "a.md", title: "Old", createdAt: Date(), deletedAt: Date())
        try await store.insertNote(old, body: "Old")
        let new = Note(captureID: nil, relativePath: "a.md", title: "New", createdAt: Date())
        try await store.insertNote(new, body: "New")
        #expect(try await store.note(id: old.id) == nil)
        #expect(try await store.indexedNotes().map(\.id) == [new.id])
    }

    @Test func ftsOverNotesIgnoresAccentsAndMatchesPrefixes() async throws {
        let store = try store()
        let base = Date(timeIntervalSince1970: 1_796_637_932)
        let hotel = Note(captureID: nil, relativePath: "h.md", title: "Hotel booking, Zürich", createdAt: base)
        let wifi = Note(captureID: nil, relativePath: "w.md", title: "Wi-Fi, studio", createdAt: base.addingTimeInterval(60))
        try await store.insertNote(hotel, body: "# Hotel booking, Zürich\nCheck-in 12 March, room 304")
        try await store.insertNote(wifi, body: "Wi-Fi, studio\nNetwork Studio-5G, room code on the card")
        #expect(try await store.searchNotes("zurich").map(\.id) == [hotel.id])
        #expect(try await store.searchNotes("stud").map(\.id) == [wifi.id])
        // Newest first; every word must match.
        #expect(try await store.searchNotes("room").map(\.id) == [wifi.id, hotel.id])
        #expect(try await store.searchNotes("room march").map(\.id) == [hotel.id])
        let snippet = try #require(try await store.searchNotes("march").first?.snippet)
        #expect(snippet.contains("\(SearchHit.markStart)March\(SearchHit.markEnd)"))
        #expect(try await store.searchNotes("   ").isEmpty)
        let since = try await store.notes(limit: 10, since: base.addingTimeInterval(1))
        #expect(since.map(\.id) == [wifi.id])
    }

    @Test func captureSearchAndAskIncludeNoteText() async throws {
        let store = try store()
        let base = Date(timeIntervalSince1970: 1_796_637_932)
        let capture = sampleCapture(base)
        let other = sampleCapture(base.addingTimeInterval(10), name: "other.png")
        try await store.insert(capture)
        try await store.insert(other)
        try await store.insertNote(Note(captureID: capture.id, relativePath: "2026/12/x.md", title: "Parcel", createdAt: base),
                                   body: "Parcel rates within Germany")
        let hits = try await store.search("germany")
        #expect(hits.map(\.id) == [capture.id])
        #expect(hits.first?.snippet?.contains("Germany") == true)
        let candidates = try await store.askCandidates(match: FTSQuery.make("germany"), includeText: true)
        #expect(candidates.map(\.id) == [capture.id])
    }

    @Test func folderSyncChangesInOneWrite() async throws {
        let store = try store()
        let capture = sampleCapture(Date())
        try await store.insert(capture)
        let kept = Note(captureID: capture.id, relativePath: "2026/12/a.md", title: "A", createdAt: Date(), fileSize: 1, fileMtime: 1)
        let gone = Note(captureID: nil, relativePath: "2026/12/b.md", title: "B", createdAt: Date())
        try await store.insertNote(kept, body: "A")
        try await store.insertNote(gone, body: "B")
        var changes = NoteSyncChanges()
        changes.updates = [.init(id: kept.id, title: "A2", body: "A2 body", size: 9, modified: 1_796_637_932)]
        changes.deletions = [gone.id]
        let attached = Note(captureID: nil, relativePath: "c.md", title: "C", createdAt: Date())
        changes.inserts = [(attached, "C body")]
        try await store.applyNotes(changes)
        #expect(try await store.note(id: kept.id)?.title == "A2")
        #expect(try await store.note(id: kept.id)?.fileSize == 9)
        #expect(try await store.noteBody(id: kept.id) == "A2 body")
        #expect(try await store.note(id: gone.id)?.deletedAt != nil)
        #expect(try await store.noteBody(id: attached.id) == "C body")
        let indexed = try await store.indexedNotes()
        #expect(Set(indexed.map(\.id)) == [kept.id, gone.id, attached.id])
        #expect(indexed.first { $0.id == gone.id }?.deleted == true)
        let images = try await store.captureImagePaths()
        #expect(images.paths[capture.relativePath] == capture.id)
        #expect(images.withNotes == [capture.id])
        // Restored: the row is back.
        var restore = NoteSyncChanges()
        restore.restores = [.init(id: gone.id, title: "B", body: "B back", size: 3, modified: 1)]
        try await store.applyNotes(restore)
        #expect(try await store.note(id: gone.id)?.deletedAt == nil)
    }
}
