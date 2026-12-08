// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import KappeShelf
@testable import KappeLibrary
import Testing
import UniformTypeIdentifiers

/// A save folder and index in a temp directory.
private struct Fixture {
    let root: URL
    let folder: URL
    let store: CaptureStore
    let sync: FolderSync

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-sync-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("Kappe", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = CaptureStore(database: try IndexDatabase(url: root.appendingPathComponent("index.sqlite")))
        sync = FolderSync(store: store, folder: folder)
    }

    func url(_ rel: String) -> URL { folder.appendingPathComponent(rel) }

    /// Writes a small real PNG (seed makes files differ in size).
    @discardableResult
    func writePNG(_ rel: String, seed: Int = 1, at url: URL? = nil) throws -> URL {
        let target = url ?? self.url(rel)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let w = 8 + seed, h = 6
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: CGFloat(seed % 7) / 7, green: 0.5, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return target
    }

    /// A capture Kappe saved itself (no file stats yet).
    func saved(_ rel: String, seed: Int = 1) async throws -> Capture {
        try writePNG(rel, seed: seed)
        let c = Capture(fileName: (rel as NSString).lastPathComponent, relativePath: rel, createdAt: Date(), width: 8, height: 6, scale: 2,
                        sourceAppName: "Sample App", onShelf: true)
        try await store.insert(c)
        return c
    }

    func active() async throws -> [Capture] { try await store.recent(limit: 1000) }
    func path(_ rel: String) -> String { url(rel).resolvingSymlinksInPath().path }
    func move(_ a: String, _ b: String) throws {
        try FileManager.default.createDirectory(at: url(b).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(a), to: url(b))
    }
}

@Suite struct SyncPlanTests {
    let id1 = UUID(), id2 = UUID()
    func disk(_ p: String, _ size: Int64 = 10, _ m: Double = 100) -> DiskFile {
        DiskFile(relativePath: p, size: size, modified: m, created: Date(timeIntervalSince1970: m))
    }

    @Test func unchangedFilesNeedNothing() {
        let plan = SyncPlan.make(indexed: [IndexedFile(id: id1, relativePath: "a.png", size: 10, modified: 100, deleted: false)],
                                 disk: [disk("a.png")])
        #expect(plan.isEmpty)
    }

    @Test func diffing() {
        let indexed = [
            IndexedFile(id: id1, relativePath: "old.png", size: 10, modified: 100, deleted: false),
            IndexedFile(id: id2, relativePath: "gone.png", size: 20, modified: 200, deleted: false),
        ]
        let plan = SyncPlan.make(indexed: indexed, disk: [disk("2026/12/new name.png", 10, 100), disk("dropped.png", 30, 300)])
        #expect(plan.moves.map(\.id) == [id1])
        #expect(plan.moves.first?.file.relativePath == "2026/12/new name.png")
        #expect(plan.deletions == [id2])
        #expect(plan.imports.map(\.relativePath) == ["dropped.png"])
    }

    @Test func editedFileIsContentChange() {
        let plan = SyncPlan.make(indexed: [IndexedFile(id: id1, relativePath: "a.png", size: 10, modified: 100, deleted: false)],
                                 disk: [disk("a.png", 11, 150)])
        #expect(plan.stats.map(\.contentChanged) == [true])
    }

    @Test func missingStatsAreFilledWithoutChange() {
        let plan = SyncPlan.make(indexed: [IndexedFile(id: id1, relativePath: "a.png", size: nil, modified: nil, deleted: false)],
                                 disk: [disk("a.png")])
        #expect(plan.stats.map(\.contentChanged) == [false])
    }

    @Test func deletedRowComesBack() {
        let indexed = [IndexedFile(id: id1, relativePath: "a.png", size: 10, modified: 100, deleted: true),
                       IndexedFile(id: id2, relativePath: "b.png", size: 20, modified: 200, deleted: true)]
        let plan = SyncPlan.make(indexed: indexed, disk: [disk("a.png"), disk("elsewhere/b.png", 20, 200)])
        #expect(plan.restores.map(\.id) == [id1, id2])
        #expect(plan.imports.isEmpty)
    }
}

@Suite(.serialized) struct FolderSyncTests {
    @Test func removedFileMarksDeleted() async throws {
        let f = try Fixture()
        let c = try await f.saved("2026/12/a.png")
        try FileManager.default.removeItem(at: f.url("2026/12/a.png"))
        try await f.sync.handle(paths: [f.path("2026/12") + "/a.png"])
        #expect(try await f.active().isEmpty)
        #expect(try await f.store.capture(id: c.id)?.deletedAt != nil)
    }

    @Test func movedToTrashMarksDeleted() async throws {
        let f = try Fixture()
        let c = try await f.saved("2026/12/a.png")
        let outside = f.root.appendingPathComponent("Trash-\(UUID().uuidString).png")
        try FileManager.default.moveItem(at: f.url("2026/12/a.png"), to: outside)
        try await f.sync.fullRescan()
        #expect(try await f.store.capture(id: c.id)?.deletedAt != nil)
        #expect(FileManager.default.fileExists(atPath: outside.path))   // never touched
    }

    @Test func renamedAndMovedWithinKeepTheCapture() async throws {
        let f = try Fixture()
        let c = try await f.saved("2026/12/a.png")
        try await f.sync.fullRescan()                       // records size and date
        try f.move("2026/12/a.png", "2026/12/Checkout.png")
        try await f.sync.handle(paths: [f.path("2026/12") + "/a.png", f.path("2026/12/Checkout.png")])
        var row = try #require(try await f.store.capture(id: c.id))
        #expect(row.relativePath == "2026/12/Checkout.png")
        #expect(row.fileName == "Checkout.png")
        #expect(row.deletedAt == nil)

        try f.move("2026/12/Checkout.png", "Projects/Checkout.png")
        try await f.sync.fullRescan()
        row = try #require(try await f.store.capture(id: c.id))
        #expect(row.relativePath == "Projects/Checkout.png")
        #expect(row.sourceAppName == "Sample App")           // same capture, details kept
    }

    @Test func folderRenameMovesEverythingInside() async throws {
        let f = try Fixture()
        let a = try await f.saved("2026/12/a.png", seed: 1)
        let b = try await f.saved("2026/12/b.png", seed: 2)
        try await f.sync.fullRescan()
        try f.move("2026/12", "2026/December")
        try await f.sync.handle(paths: [f.path("2026") + "/12", f.path("2026/December")])
        #expect(try await f.store.capture(id: a.id)?.relativePath == "2026/December/a.png")
        #expect(try await f.store.capture(id: b.id)?.relativePath == "2026/December/b.png")
    }

    @Test func newImageIsImportedWithAttributes() async throws {
        let f = try Fixture()
        let url = try f.writePNG("Dropped/screen.png", seed: 3)
        CaptureAttributes.write(.init(starred: true, note: "From the old Mac"), to: url)
        try Data("not an image".utf8).write(to: f.url("Dropped/readme.txt"))
        try await f.sync.handle(paths: [f.path("Dropped/screen.png"), f.path("Dropped/readme.txt")])
        let rows = try await f.active()
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.relativePath == "Dropped/screen.png")
        #expect(row.sourceAppName == nil && row.sourceBundleId == nil)
        #expect(row.textStatus == .pending)
        #expect(row.starred)
        #expect(row.note == "From the old Mac")
        #expect(row.width == 11 && row.height == 6 && row.scale == 2)
        #expect(!row.onShelf)
        let created = try url.resourceValues(forKeys: [.creationDateKey]).creationDate!
        #expect(abs(row.createdAt.timeIntervalSince(created)) < 1)
    }

    @Test func filesOutsideTheFolderAreIgnored() async throws {
        let f = try Fixture()
        let sibling = f.root.appendingPathComponent("Kappe Old", isDirectory: true)   // shares the name prefix
        let outside = try f.writePNG("", seed: 4, at: sibling.appendingPathComponent("x.png"))
        let hidden = try f.writePNG(".hidden/y.png", seed: 5)
        try await f.sync.handle(paths: [outside.resolvingSymlinksInPath().path, hidden.resolvingSymlinksInPath().path, "/tmp"])
        try await f.sync.fullRescan()
        #expect(try await f.active().isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func rescanCatchesChangesWhileNotRunning() async throws {
        let f = try Fixture()
        let keep = try await f.saved("2026/12/keep.png", seed: 1)
        let remove = try await f.saved("2026/12/remove.png", seed: 2)
        let rename = try await f.saved("2026/12/rename.png", seed: 3)
        try await f.sync.fullRescan()
        try FileManager.default.removeItem(at: f.url("2026/12/remove.png"))
        try f.move("2026/12/rename.png", "2026/12/renamed.png")
        try f.writePNG("2026/12/new.png", seed: 6)
        let summary = try await f.sync.fullRescan()
        #expect(summary.deleted == 1 && summary.moved == 1 && summary.imported == 1)
        #expect(try await f.store.capture(id: remove.id)?.deletedAt != nil)
        #expect(try await f.store.capture(id: rename.id)?.relativePath == "2026/12/renamed.png")
        #expect(try await f.store.capture(id: keep.id)?.deletedAt == nil)
        let again = try await f.sync.fullRescan()
        #expect(again.moved + again.deleted + again.imported + again.restored + again.updated == 0)
    }

    @Test func restoredFromTrashComesBack() async throws {
        let f = try Fixture()
        let c = try await f.saved("2026/12/a.png")
        try await f.sync.fullRescan()
        let trash = f.root.appendingPathComponent("a.png")
        try FileManager.default.moveItem(at: f.url("2026/12/a.png"), to: trash)
        try await f.sync.fullRescan()
        #expect(try await f.store.capture(id: c.id)?.deletedAt != nil)
        try FileManager.default.moveItem(at: trash, to: f.url("2026/12/a.png"))
        try await f.sync.fullRescan()
        #expect(try await f.store.capture(id: c.id)?.deletedAt == nil)
    }

    @Test func rebuiltIndexRestoresStarAndNote() async throws {
        let f = try Fixture()
        let url = try f.writePNG("2026/12/a.png")
        CaptureAttributes.write(.init(starred: true, note: "Keep for the release notes"), to: url)
        // A fresh index for the same folder.
        let store = CaptureStore(database: try IndexDatabase(url: f.root.appendingPathComponent("rebuilt.sqlite")))
        try await FolderSync(store: store, folder: f.folder).fullRescan()
        let row = try #require(try await store.recent(limit: 10).first)
        #expect(row.starred && row.note == "Keep for the release notes")
    }

    @Test func unreadableFolderSkipsTheRescan() async throws {
        let f = try Fixture()
        let c = try await f.saved("a.png")
        try FileManager.default.removeItem(at: f.folder)
        try await f.sync.fullRescan()
        #expect(try await f.store.capture(id: c.id)?.deletedAt == nil)
    }

    @Test func tenThousandFilesStayFast() throws {
        let f = try Fixture()
        let data = Data(repeating: 7, count: 16)
        var indexed: [IndexedFile] = []
        var made: Set<String> = []
        for i in 0..<10_000 {
            let rel = "\(2000 + i / 1000)/\(String(format: "%02d", i % 12 + 1))/f\(i).png"
            let url = f.url(rel)
            if made.insert(url.deletingLastPathComponent().path).inserted {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try data.write(to: url)
            indexed.append(IndexedFile(id: UUID(), relativePath: rel, size: 16, modified: 0, deleted: false))
        }
        let started = Date()
        let disk = try #require(FolderScanner.scan(f.folder))
        let plan = SyncPlan.make(indexed: indexed, disk: disk)
        let elapsed = Date().timeIntervalSince(started)
        #expect(disk.count == 10_000)
        #expect(plan.stats.count == 10_000)   // dates differ from the made-up ones: compared, not hashed
        #expect(elapsed < 3, "scan and diff took \(elapsed) s")
        print("10,000 files scanned and compared in \(Int(elapsed * 1000)) ms")
    }

    @Test func watcherReportsFileEvents() async throws {
        let f = try Fixture()
        let received = Received()
        let watcher = FolderWatcher(folder: f.folder, latency: 0.1) { paths in Task { await received.add(paths ?? []) } }
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try f.writePNG("live.png")
        for _ in 0..<50 where await !received.contains(suffix: "/live.png") { try await Task.sleep(for: .milliseconds(100)) }
        #expect(await received.contains(suffix: "/live.png"))
    }
}

private actor Received {
    var paths: [String] = []
    func add(_ p: [String]) { paths += p }
    func contains(suffix: String) -> Bool { paths.contains { $0.hasSuffix(suffix) } }
}

/// Moves files to a folder of its own instead of the real Trash, remembering where each went.
private final class TestTrash: Trash, @unchecked Sendable {
    let folder: URL
    private(set) var places: [URL: URL] = [:]
    init(_ folder: URL) { self.folder = folder }
    func trash(_ url: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: target)
        places[url] = target
    }
}

@Suite struct CleanupRestoreTests {
    @Test func aCleanedUpCaptureAndItsNoteComeBackWhenPutBack() async throws {
        let f = try Fixture()
        var c = try await f.saved("2026/10/Kappe 2026-10-01 at 09.00.00.png")
        try await f.store.setOnShelf(id: c.id, false)
        c.onShelf = false
        let note = try await NoteWriter.keep(text: "Shipping rates", capture: c, saveFolder: f.folder, store: f.store).note
        try await f.sync.fullRescan()   // file stats recorded
        let trash = TestTrash(f.root.appendingPathComponent("Trash", isDirectory: true))
        let cleanup = AutoCleanup(store: f.store, editFiles: EditFiles(base: f.root.appendingPathComponent("Support")), trash: trash)
        let later = Date().addingTimeInterval(31 * 86_400)
        let report = try await cleanup.run(rule: CleanupRule(enabled: true, afterDays: 30), saveFolder: f.folder, now: later)
        #expect(report.captures == 1 && report.notes == 1)
        #expect(try await f.active().isEmpty)
        #expect(try await f.store.note(forCapture: c.id) == nil)
        // A rescan while the files are in the Trash changes nothing.
        try await f.sync.fullRescan()
        #expect(try await f.active().isEmpty)

        // Put Back from the Trash: the folder sync restores both rows.
        for (original, trashed) in trash.places { try FileManager.default.moveItem(at: trashed, to: original) }
        let summary = try await f.sync.fullRescan()
        #expect(summary.restored == 1)
        #expect(try await f.active().map(\.id) == [c.id])
        #expect(try await f.store.note(forCapture: c.id)?.id == note.id)
    }
}

@Suite struct ManualDeleteTests {
    @Test func deleteTrashesTheOriginalAndEditsAndKeepsTheNote() async throws {
        let f = try Fixture()
        let c = try await f.saved("2026/12/Kappe 2026-12-01 at 09.00.00.png")
        let note = try await NoteWriter.keep(text: "Shipping rates", capture: c, saveFolder: f.folder, store: f.store).note
        try await f.sync.fullRescan()
        let support = f.root.appendingPathComponent("Support", isDirectory: true)
        let editFiles = EditFiles(base: support)
        let original = support.appendingPathComponent("originals/\(Capture.key(c.id)).png")
        let edits = support.appendingPathComponent("edits/\(Capture.key(c.id)).json")
        for url in [original, edits] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let trash = TestTrash(f.root.appendingPathComponent("Trash", isDirectory: true))
        let cache = ThumbnailCache(folder: f.root.appendingPathComponent("Thumbs"), pixelSize: CGSize(width: 64, height: 64))

        let failures = await CaptureTrash.trash([c], folder: f.folder, store: f.store, cache: cache, editFiles: editFiles, trash: trash)
        #expect(failures.count == 0)
        #expect(trash.places.count == 3)   // image, original, edit JSON
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(!FileManager.default.fileExists(atPath: edits.path))
        #expect(try await f.active().isEmpty)
        // The Text note stays, in its file and in the index.
        #expect(FileManager.default.fileExists(atPath: note.fileURL(saveFolder: f.folder).path))
        #expect(try await f.store.note(id: note.id)?.deletedAt == nil)

        // Put Back: the capture returns under the same id, and its original and edits are where the editor looks.
        for (from, trashed) in trash.places { try FileManager.default.moveItem(at: trashed, to: from) }
        let summary = try await f.sync.fullRescan()
        #expect(summary.restored == 1)
        #expect(try await f.active().map(\.id) == [c.id])
        #expect(editFiles.files(for: c.id).filter { FileManager.default.fileExists(atPath: $0.path) }.count == 2)
    }
}

@MainActor @Suite struct ThumbnailMemoryTests {
    @Test func scrollingThroughManyCapturesKeepsAtMostTheLimitInMemory() async throws {
        let f = try Fixture()
        var rows: [Capture] = []
        for i in 0..<120 {
            rows.append(try await f.saved(String(format: "2026/12/Kappe %04d.png", i), seed: i % 5))
        }
        let cache = ThumbnailCache(folder: f.root.appendingPathComponent("Thumbs"), pixelSize: CGSize(width: 32, height: 32))
        let model = LibraryModel(store: nil, cache: cache, folder: { f.folder }, leavingSoon: LeavingSoon(enabled: false, afterDays: 30, now: Date()))
        model.apply(rows)
        for capture in rows { model.loadThumbnail(for: capture) }
        let limit = model.thumbnailMemoryLimit
        #expect(limit < rows.count)
        for _ in 0..<500 where model.thumbnailCount < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.thumbnailCount == limit)
        // A thumbnail that was let go loads again.
        let first = rows[0]
        if model.thumbnail(first.id) == nil {
            model.loadThumbnail(for: first)
            for _ in 0..<200 where model.thumbnail(first.id) == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.thumbnail(first.id) != nil)
        }
    }
}
