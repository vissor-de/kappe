// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
@testable import KappeLibrary
import Testing
import UniformTypeIdentifiers

/// A save folder with an index, for Text notes.
private struct NoteFixture {
    let root: URL
    let folder: URL
    let store: CaptureStore
    let sync: FolderSync

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-notes-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("Kappe", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = CaptureStore(database: try IndexDatabase(url: root.appendingPathComponent("index.sqlite")))
        sync = FolderSync(store: store, folder: folder)
    }

    func url(_ rel: String) -> URL { folder.appendingPathComponent(rel) }
    func path(_ rel: String) -> String { url(rel).resolvingSymlinksInPath().path }

    /// A capture Kappe saved, with a real PNG file.
    func capture(_ rel: String, app: String? = "Brannow") async throws -> Capture {
        let target = url(rel)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ctx = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(dest))
        let c = Capture(fileName: (rel as NSString).lastPathComponent, relativePath: rel, createdAt: Date(), width: 8, height: 6, scale: 2,
                        sourceAppName: app, onShelf: false)
        try await store.insert(c)
        _ = try await sync.fullRescan()   // file stats in the index, so later rescans see no capture change
        return c
    }

    func write(_ rel: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: url(rel).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(rel))
    }

    func read(_ rel: String) throws -> String { try String(contentsOf: url(rel), encoding: .utf8) }
}

private func disk(_ rel: String, size: Int64 = 10, modified: Double = 1) -> DiskFile {
    DiskFile(relativePath: rel, size: size, modified: modified, created: Date(timeIntervalSince1970: 0))
}

@Suite struct NoteSyncPlanTests {
    @Test func changedRemovedAttachedIgnoredRestored() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let capA = UUID(), capNew = UUID(), capNoted = UUID()
        let indexed = [
            IndexedNote(id: a, captureID: capA, relativePath: "a.md", size: 10, modified: 1, deleted: false),          // unchanged
            IndexedNote(id: b, captureID: nil, relativePath: "b.md", size: 10, modified: 1, deleted: false),           // edited outside
            IndexedNote(id: c, captureID: nil, relativePath: "c.md", size: 10, modified: 1, deleted: false),           // removed
            IndexedNote(id: d, captureID: nil, relativePath: "d.md", size: 10, modified: 1, deleted: true),            // put back
        ]
        let files = [disk("a.md"), disk("b.md", size: 12, modified: 2), disk("d.md"),
                     disk("2026/new.md"), disk("2026/noted.md"), disk("readme.md")]
        let plan = NoteSyncPlan.make(indexed: indexed, disk: files,
                                     captures: ["2026/new.png": capNew, "2026/noted.jpeg": capNoted, "a.png": capA],
                                     withNotes: [capA, capNoted])
        #expect(plan.updates.map(\.id) == [b])
        #expect(plan.deletions == [c])
        #expect(plan.restores.map(\.id) == [d])
        #expect(plan.attaches.map(\.captureID) == [capNew])
        #expect(plan.attaches.first?.file.relativePath == "2026/new.md")
        // A capture that has a note, and a file next to no capture, are left alone.
        #expect(plan.ignored.map(\.relativePath) == ["2026/noted.md", "readme.md"])
    }

    @Test func oneFilePerCaptureWhenTwoMatch() {
        let cap = UUID()
        let plan = NoteSyncPlan.make(indexed: [], disk: [disk("x.md"), disk("x.MD")], captures: ["x.png": cap], withNotes: [])
        #expect(plan.attaches.count <= 1)
    }

    @Test func nothingToDo() {
        let id = UUID()
        let plan = NoteSyncPlan.make(indexed: [IndexedNote(id: id, captureID: nil, relativePath: "a.md", size: 10, modified: 1, deleted: false)],
                                     disk: [disk("a.md")], captures: [:], withNotes: [])
        #expect(plan.isEmpty)
    }
}

@Suite(.serialized) struct NoteFolderSyncTests {
    @Test func keptNoteSitsNextToTheImage() async throws {
        let f = try NoteFixture()
        let capture = try await f.capture("2026/12/Kappe 2026-12-07 at 11.05.32.png")
        let outcome = try await NoteWriter.keep(text: "  \nShipping rates   \n\n\n\nParcel rates within Germany\n", capture: capture,
                                                saveFolder: f.folder, store: f.store, now: Date(timeIntervalSince1970: 1_796_637_932))
        guard case let .created(note) = outcome else { Issue.record("expected a new note"); return }
        #expect(note.relativePath == "2026/12/Kappe 2026-12-07 at 11.05.32.md")
        #expect(note.title == "Shipping rates")
        let text = try f.read(note.relativePath)
        #expect(text == "---\ncapture: \(Capture.key(capture.id))\napp: Brannow\ncreated: 2026-12-07T10:05:32Z\ntitle: Shipping rates\n---\n\n"
            + "Shipping rates\n\nParcel rates within Germany\n")
        #expect(try await f.store.noteBody(id: note.id) == "Shipping rates\n\nParcel rates within Germany")
        // A rescan right after sees nothing new.
        let summary = try await f.sync.fullRescan()
        #expect(summary.notes == 0)
    }

    @Test func oneNotePerCapture() async throws {
        let f = try NoteFixture()
        let capture = try await f.capture("a.png")
        let first = try await NoteWriter.keep(text: "First", capture: capture, saveFolder: f.folder, store: f.store)
        let second = try await NoteWriter.keep(text: "Second", capture: capture, saveFolder: f.folder, store: f.store)
        guard case let .existing(existing) = second else { Issue.record("expected the existing note"); return }
        #expect(existing.id == first.note.id)
        #expect(try f.read("a.md").hasSuffix("\n\nFirst\n"))
        #expect(try await f.store.noteCount() == 1)
    }

    @Test func anExistingFileIsIndexedNotOverwritten() async throws {
        let f = try NoteFixture()
        let capture = try await f.capture("b.png")
        try f.write("b.md", "# My own notes\nKeep me")
        let outcome = try await NoteWriter.keep(text: "Recognised", capture: capture, saveFolder: f.folder, store: f.store)
        guard case let .existing(note) = outcome else { Issue.record("expected the existing file"); return }
        #expect(note.title == "My own notes" && note.captureID == capture.id)
        #expect(try f.read("b.md") == "# My own notes\nKeep me")
    }

    @Test func saveRewritesTitleAndKeepsFrontMatter() async throws {
        let f = try NoteFixture()
        let capture = try await f.capture("c.png", app: "Quellis")
        let note = try await NoteWriter.keep(text: "Old title\nBody", capture: capture, saveFolder: f.folder, store: f.store).note
        let saved = try await NoteWriter.save(note, body: "# Hotel booking, Zürich\nRoom 304", saveFolder: f.folder, store: f.store)
        #expect(saved.title == "Hotel booking, Zürich")
        let parsed = NoteFile.parse(try f.read("c.md"))
        #expect(parsed.meta.app == "Quellis" && parsed.meta.capture == capture.id && parsed.meta.title == "Hotel booking, Zürich")
        #expect(parsed.body == "# Hotel booking, Zürich\nRoom 304")
        #expect(try await f.store.searchNotes("zurich").map(\.id) == [note.id])
        #expect(try await f.sync.fullRescan().notes == 0)
    }

    @Test func trashMovesTheFileAndKeepsTheCapture() async throws {
        let f = try NoteFixture()
        let capture = try await f.capture("d.png")
        let note = try await NoteWriter.keep(text: "Bye", capture: capture, saveFolder: f.folder, store: f.store).note
        try await NoteWriter.trash(note, saveFolder: f.folder, store: f.store)
        #expect(!FileManager.default.fileExists(atPath: f.url("d.md").path))
        #expect(FileManager.default.fileExists(atPath: f.url("d.png").path))
        #expect(try await f.store.note(forCapture: capture.id) == nil)
        #expect(try await f.store.capture(id: capture.id)?.deletedAt == nil)
        // Keep as text again makes a new note.
        let again = try await NoteWriter.keep(text: "Hello again", capture: capture, saveFolder: f.folder, store: f.store)
        guard case .created = again else { Issue.record("expected a new note"); return }
    }

    @Test func rescanSeesChangedRemovedAttachedAndIgnoredFiles() async throws {
        let f = try NoteFixture()
        let a = try await f.capture("a.png")
        let b = try await f.capture("sub/b.png")
        let c = try await f.capture("c.png")
        let noteA = try await NoteWriter.keep(text: "Alpha", capture: a, saveFolder: f.folder, store: f.store).note
        let noteB = try await NoteWriter.keep(text: "Bravo", capture: b, saveFolder: f.folder, store: f.store).note

        // Changed outside Kappe (different size and date).
        try f.write("a.md", "---\ncapture: \(Capture.key(a.id))\n---\n\n# Alpha edited\nin another editor")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: f.url("a.md").path)
        // Removed.
        try FileManager.default.removeItem(at: f.url("sub/b.md"))
        // New next to a capture without a note.
        try f.write("c.md", "Charlie, written by hand")
        // Next to nothing: ignored.
        try f.write("README.md", "not a note")

        let summary = try await f.sync.fullRescan()
        #expect(summary.notes == 3)
        #expect(try await f.store.note(id: noteA.id)?.title == "Alpha edited")
        #expect(try await f.store.noteBody(id: noteA.id) == "# Alpha edited\nin another editor")
        #expect(try await f.store.note(id: noteB.id)?.deletedAt != nil)
        let attached = try #require(try await f.store.note(forCapture: c.id))
        #expect(attached.relativePath == "c.md" && attached.title == "Charlie, written by hand")
        #expect(try await f.store.noteCount() == 2)
        #expect(try await f.store.indexedNotes().contains { $0.relativePath == "README.md" } == false)
        // Ignored notes do not upset the capture index either.
        #expect(try await f.store.recent(limit: 10).count == 3)

        // Put back: restored.
        try f.write("sub/b.md", "Bravo is back")
        #expect(try await f.sync.fullRescan().notes == 1)
        #expect(try await f.store.note(id: noteB.id)?.deletedAt == nil)
        #expect(try await f.store.noteBody(id: noteB.id) == "Bravo is back")
    }

    @Test func fsEventsPathsUpdateNotes() async throws {
        let f = try NoteFixture()
        let a = try await f.capture("a.png")
        let note = try await NoteWriter.keep(text: "Alpha", capture: a, saveFolder: f.folder, store: f.store).note
        try f.write("a.md", "Alpha, changed outside Kappe")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(20)], ofItemAtPath: f.url("a.md").path)
        _ = try await f.sync.handle(paths: [f.path("a.md")])
        #expect(try await f.store.note(id: note.id)?.title == "Alpha, changed outside Kappe")
        try FileManager.default.removeItem(at: f.url("a.md"))
        _ = try await f.sync.handle(paths: [f.url("a.md").path])
        #expect(try await f.store.note(forCapture: a.id) == nil)
    }
}

@MainActor
@Suite struct NoteAutosaveTests {
    final class Saves: @unchecked Sendable {
        var items: [(UUID, String)] = []
    }

    @Test func savesOnceAfterTypingStops() async throws {
        let saves = Saves()
        let autosave = NoteAutosave(delay: .milliseconds(100)) { id, body in saves.items.append((id, body)) }
        let id = UUID()
        autosave.changed(id: id, body: "H")
        try await Task.sleep(for: .milliseconds(40))
        autosave.changed(id: id, body: "He")
        try await Task.sleep(for: .milliseconds(40))
        autosave.changed(id: id, body: "Hello")
        #expect(saves.items.isEmpty)
        try await Task.sleep(for: .milliseconds(300))
        #expect(saves.items.map(\.1) == ["Hello"])
        #expect(autosave.pending == nil)
    }

    @Test func flushSavesNowAndSwitchingSavesThePreviousNote() async throws {
        let saves = Saves()
        let autosave = NoteAutosave(delay: .seconds(10)) { id, body in saves.items.append((id, body)) }
        let a = UUID(), b = UUID()
        autosave.changed(id: a, body: "Alpha")
        autosave.changed(id: b, body: "Bravo")
        try await Task.sleep(for: .milliseconds(50))
        #expect(saves.items.map(\.0) == [a])
        await autosave.flush()
        #expect(saves.items.map(\.1) == ["Alpha", "Bravo"])
        await autosave.flush()   // nothing pending: no second save
        #expect(saves.items.count == 2)
    }

    /// The Library's capture Note: typed text not yet saved (600 ms pause) is written by the flush that
    /// closing the Library and quitting run.
    @Test func captureNoteIsWrittenByTheFlushOnCloseOrQuit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-note-\(UUID().uuidString).sqlite")
        let store = CaptureStore(database: try IndexDatabase(url: url))
        let capture = Capture(fileName: "a.png", relativePath: "2026/12/a.png", createdAt: Date(), width: 10, height: 10, scale: 2)
        try await store.insert(capture)
        let model = LibraryModel(store: store, cache: .shared, folder: { FileManager.default.temporaryDirectory },
                                 leavingSoon: LeavingSoon(enabled: false, afterDays: 30, now: Date()))
        let autosave = NoteAutosave(delay: .milliseconds(600)) { id, note in await model.setNote(id, note) }
        autosave.changed(id: capture.id, body: "Ask Brannow about the invoice")
        await autosave.flush()   // before the pause is over
        #expect(try await store.capture(id: capture.id)?.note == "Ask Brannow about the invoice")
        #expect(autosave.pending == nil)
    }

    @Test func defaultDelayIs500ms() {
        #expect(NoteAutosave.delay == .milliseconds(500))
    }
}

@MainActor
@Suite struct NotesModelTests {
    @Test func listSearchAndSelection() async throws {
        let f = try NoteFixture()
        let a = try await f.capture("a.png")
        let b = try await f.capture("b.png", app: "Quellis")
        let noteA = try await NoteWriter.keep(text: "Shipping rates\nParcel rates within Germany", capture: a, saveFolder: f.folder,
                                              store: f.store, now: Date(timeIntervalSince1970: 1_000)).note
        let noteB = try await NoteWriter.keep(text: "Hotel booking, Zürich\nRoom 304", capture: b, saveFolder: f.folder,
                                              store: f.store, now: Date(timeIntervalSince1970: 2_000)).note
        let model = NotesModel(store: f.store)
        model.apply(try await f.store.noteSummaries())
        #expect(model.count == 2)
        #expect(model.visible.map(\.id) == [noteB.id, noteA.id])
        #expect(model.selectedID == noteB.id)   // the first note is selected
        #expect(model.visible.first?.appName == "Quellis")
        #expect(model.visible.last?.preview == "Parcel rates within Germany")

        model.query = "germ"
        await model.searchSettled()
        #expect(model.visible.map(\.id) == [noteA.id])
        #expect(model.selectedID == noteA.id)

        // Reveal clears a search that hides the note.
        model.reveal(noteB.id)
        #expect(model.query.isEmpty && model.selectedID == noteB.id && model.visible.count == 2)
        #expect(await model.body(for: noteB.id) == "Hotel booking, Zürich\nRoom 304")
    }
}

/// The Apple Intelligence clean-up replaces a note only while it is as Keep as text wrote it (Phase 11 step 2).
@Suite(.serialized) struct NoteCleanupWriteTests {
    private let cleaned = "# Shipping rates, December\n\nParcel rates within Germany\n\n| Weight | Price |\n|---|---|\n| 2 kg | 5,49 € |"

    private func kept(_ f: NoteFixture, _ rel: String) async throws -> (Capture, Note) {
        let capture = try await f.capture(rel)
        let made = try await NoteWriter.keep(text: "Shipping rates\nParcel rates within Germany\nWeight Price\n2 kg 5,49 €", capture: capture,
                                             saveFolder: f.folder, store: f.store)
        return (capture, try #require(try await f.store.note(id: made.note.id)))
    }

    @Test func uneditedNoteIsReplacedWithTitleInFrontMatterAndHeading() async throws {
        let f = try NoteFixture()
        let (capture, note) = try await kept(f, "a.png")
        let original = try #require(try await f.store.noteBody(id: note.id))
        #expect(try await f.store.needsCleanup(id: note.id))
        let wrote = try await NoteWriter.applyCleanup(note, original: original, title: "Shipping rates, December", body: cleaned,
                                                      saveFolder: f.folder, store: f.store)
        #expect(wrote)
        let parsed = NoteFile.parse(try f.read("a.md"))
        #expect(parsed.meta.title == "Shipping rates, December")
        #expect(parsed.meta.capture == capture.id && parsed.meta.app == "Brannow")
        #expect(parsed.body == cleaned)
        let row = try #require(try await f.store.note(id: note.id))
        #expect(row.aiCleaned && row.title == "Shipping rates, December")
        #expect(try await f.store.needsCleanup(id: note.id) == false)
        #expect(try await f.store.searchNotes("weight").map(\.id) == [note.id])
        // A later edit keeps the flag; the sync sees no outside change.
        let saved = try await NoteWriter.save(row, body: cleaned + "\nmore", saveFolder: f.folder, store: f.store)
        #expect(saved.aiCleaned)
        #expect(try await f.store.note(id: note.id)?.aiCleaned == true)
        #expect(try await f.sync.fullRescan().notes == 0)
    }

    @Test func editedInTheEditorIsNotReplaced() async throws {
        let f = try NoteFixture()
        let (_, note) = try await kept(f, "b.png")
        let original = try #require(try await f.store.noteBody(id: note.id))
        try await NoteWriter.save(note, body: original + "\nmy own line", saveFolder: f.folder, store: f.store)
        let wrote = try await NoteWriter.applyCleanup(note, original: original, title: "Shipping rates", body: cleaned,
                                                      saveFolder: f.folder, store: f.store)
        #expect(!wrote)
        #expect(NoteFile.parse(try f.read("b.md")).body == original + "\nmy own line")
        #expect(try await f.store.note(id: note.id)?.aiCleaned == false)
        #expect(try await f.store.needsCleanup(id: note.id) == false)   // not picked by the backfill either
    }

    @Test func changedOnDiskButNotSyncedYetIsNotReplaced() async throws {
        let f = try NoteFixture()
        let (_, note) = try await kept(f, "c.png")
        let original = try #require(try await f.store.noteBody(id: note.id))
        try f.write("c.md", "---\ntitle: x\n---\n\nTyped in another editor")
        let wrote = try await NoteWriter.applyCleanup(note, original: original, title: "Shipping rates", body: cleaned,
                                                      saveFolder: f.folder, store: f.store)
        #expect(!wrote)
        #expect(NoteFile.parse(try f.read("c.md")).body == "Typed in another editor")
    }

    @Test func deletedOrDifferentTextIsNotReplaced() async throws {
        let f = try NoteFixture()
        let (_, note) = try await kept(f, "d.png")
        let wrong = try await NoteWriter.applyCleanup(note, original: "something else", title: "Shipping rates", body: cleaned,
                                                      saveFolder: f.folder, store: f.store)
        #expect(!wrong)
        try await NoteWriter.trash(note, saveFolder: f.folder, store: f.store)
        let original = "Shipping rates\nParcel rates within Germany\nWeight Price\n2 kg 5,49 €"
        let gone = try await NoteWriter.applyCleanup(note, original: original, title: "Shipping rates", body: cleaned,
                                                     saveFolder: f.folder, store: f.store)
        #expect(!gone)
    }

    @MainActor
    @Test func theActionReplacementIsHandedToTheEditor() {
        let model = NotesModel(store: nil)
        let id = UUID()
        model.replacement = NoteReplacement(id: id, body: "x")
        let again = NoteReplacement(id: id, body: "x")
        #expect(model.replacement != again)   // a new token: applied again
        model.cleaning.insert(id)
        #expect(model.cleaning.contains(id))
    }
}
