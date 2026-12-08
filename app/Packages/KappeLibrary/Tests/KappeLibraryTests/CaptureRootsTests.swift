// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
@testable import KappeLibrary
import Testing
import UniformTypeIdentifiers

/// Two folders and an index in a temp directory: the save folder "Old" and a new one "New".
private struct Roots {
    let base: URL
    let old: URL
    let new: URL
    let store: CaptureStore

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-roots-\(UUID().uuidString)", isDirectory: true)
        old = base.appendingPathComponent("Old", isDirectory: true)
        new = base.appendingPathComponent("New", isDirectory: true)
        for folder in [old, new] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        store = CaptureStore(database: try IndexDatabase(url: base.appendingPathComponent("index.sqlite")))
    }

    @discardableResult
    func writePNG(_ url: URL, seed: Int = 1) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let w = 8 + seed, h = 6
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: CGFloat(seed % 7) / 7, green: 0.5, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    /// A capture saved into the save folder `old`.
    func saved(_ rel: String, seed: Int = 1, starred: Bool = false, note: String? = nil) async throws -> Capture {
        let url = try writePNG(old.appendingPathComponent(rel), seed: seed)
        let c = Capture(fileName: (rel as NSString).lastPathComponent, relativePath: rel, createdAt: Date(timeIntervalSince1970: Double(1_000 + seed)),
                        width: 8, height: 6, scale: 2, note: note, starred: starred)
        try await store.insert(c)
        CaptureAttributes.write(.init(starred: starred, note: note), to: url)
        return c
    }

    func all() async throws -> [UUID: Capture] {
        Dictionary(uniqueKeysWithValues: try await store.recent(limit: 1000).map { ($0.id, $0) })
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

@Suite struct FolderMoveTests {
    @Test func moveKeepsYearMonthPathsAndAttributes() async throws {
        let r = try Roots()
        let a = try await r.saved("2026/11/Kappe 2026-11-30 at 09.00.00.png", seed: 1, starred: true, note: "Invoice for Q4")
        let b = try await r.saved("2026/12/Kappe 2026-12-07 at 11.05.32.png", seed: 2)

        let steps = Steps()
        let result = FolderMover.move(try await r.store.liveCaptures(), saveFolder: r.old, to: r.new) { done, _ in
            steps.append(done)
        }
        #expect(result.failed.isEmpty)
        #expect(Set(result.moved.map(\.relativePath)) == [a.relativePath, b.relativePath])
        #expect(steps.values == [1, 2])
        #expect(r.exists(r.new.appendingPathComponent(a.relativePath)))
        #expect(r.exists(r.new.appendingPathComponent(b.relativePath)))
        #expect(!r.exists(r.old.appendingPathComponent(a.relativePath)))
        // Emptied month and year folders are removed; the old save folder itself stays.
        #expect(!r.exists(r.old.appendingPathComponent("2026")))
        #expect(r.exists(r.old))
        // Star and note travel with the file.
        let attributes = CaptureAttributes.read(from: r.new.appendingPathComponent(a.relativePath))
        #expect(attributes == .init(starred: true, note: "Invoice for Q4"))

        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new), moved: result.moved)
        let rows = try await r.all()
        #expect(rows.count == 2)
        #expect(rows.values.allSatisfy { $0.root == nil })
        #expect(rows[a.id]?.fileURL(saveFolder: r.new).path == r.new.appendingPathComponent(a.relativePath).path)
        #expect(rows[a.id]?.starred == true)
    }

    @Test func nameCollisionsGetTheSpaceNumberRule() async throws {
        let r = try Roots()
        let rel = "2026/12/Kappe 2026-12-07 at 11.05.32.png"
        let a = try await r.saved(rel, seed: 1)
        // The new folder already has files with that name and its " 2" variant.
        try r.writePNG(r.new.appendingPathComponent(rel), seed: 5)
        try r.writePNG(r.new.appendingPathComponent("2026/12/Kappe 2026-12-07 at 11.05.32 2.png"), seed: 6)

        let result = FolderMover.move([a], saveFolder: r.old, to: r.new)
        #expect(result.moved.map(\.relativePath) == ["2026/12/Kappe 2026-12-07 at 11.05.32 3.png"])
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new), moved: result.moved)
        let row = try #require(try await r.all()[a.id])
        #expect(row.fileName == "Kappe 2026-12-07 at 11.05.32 3.png")
        #expect(row.relativePath == "2026/12/Kappe 2026-12-07 at 11.05.32 3.png")
        // The files already there were not touched.
        #expect(r.exists(r.new.appendingPathComponent(rel)))
    }

    @Test func missingFileStaysWithItsFolderAndIsNotDeleted() async throws {
        let r = try Roots()
        let a = try await r.saved("2026/12/a.png", seed: 1)
        let gone = try await r.saved("2026/12/b.png", seed: 2)
        try FileManager.default.removeItem(at: r.old.appendingPathComponent(gone.relativePath))

        let result = FolderMover.move(try await r.store.liveCaptures(), saveFolder: r.old, to: r.new)
        #expect(result.failed == [gone.id])
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new), moved: result.moved)
        let rows = try await r.all()
        #expect(rows[a.id]?.root == nil)
        #expect(rows[gone.id]?.root == Capture.rootPath(r.old))
        #expect(rows[gone.id]?.deletedAt == nil)
    }
}

@Suite struct CaptureRootsTests {
    @Test func keepInPlaceIndexesAndWatchesBothFolders() async throws {
        let r = try Roots()
        let a = try await r.saved("2026/12/a.png", seed: 1, starred: true)

        // Keep where they are: the old folder's rows get its path as root; nothing is deleted.
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new))
        let kept = try #require(try await r.all()[a.id])
        #expect(kept.root == Capture.rootPath(r.old))
        #expect(kept.deletedAt == nil)
        #expect(kept.fileURL(saveFolder: r.new).path == r.old.appendingPathComponent("2026/12/a.png").path)
        #expect(try await r.store.otherRoots() == [Capture.rootPath(r.old)])
        #expect(try await r.store.countInSaveFolder() == 0)

        // Launch rescan of both roots: nothing changes for the kept capture.
        let newSync = FolderSync(store: r.store, folder: r.new, excluding: [r.old])
        let oldSync = FolderSync(store: r.store, folder: r.old, isSaveFolder: false, excluding: [r.new])
        #expect(try await newSync.fullRescan().deleted == 0)
        let kept1 = try await oldSync.fullRescan()
        #expect(kept1.files == 1 && kept1.deleted == 0 && kept1.imported == 0 && kept1.moved == 0)

        // A new capture in the new folder, a file dropped into the old one: each lands in its own root.
        try r.writePNG(r.new.appendingPathComponent("2026/12/new.png"), seed: 3)
        try r.writePNG(r.old.appendingPathComponent("dropped.png"), seed: 4)
        #expect(try await newSync.fullRescan().imported == 1)
        #expect(try await oldSync.fullRescan().imported == 1)
        let rows = try await r.all().values
        #expect(rows.first { $0.fileName == "new.png" }?.root == nil)
        #expect(rows.first { $0.fileName == "dropped.png" }?.root == Capture.rootPath(r.old))

        // A file removed from the old folder marks only that capture deleted.
        try FileManager.default.removeItem(at: r.old.appendingPathComponent("2026/12/a.png"))
        #expect(try await oldSync.fullRescan().deleted == 1)
        #expect(try await r.all()[a.id] == nil)
        #expect(try await r.all().count == 2)
    }

    @Test func samePathInBothRootsAreTwoCaptures() async throws {
        let r = try Roots()
        let a = try await r.saved("2026/12/same.png", seed: 1)
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new))
        try r.writePNG(r.new.appendingPathComponent("2026/12/same.png"), seed: 2)
        let newSync = FolderSync(store: r.store, folder: r.new)
        #expect(try await newSync.fullRescan().imported == 1)
        #expect(try await r.all().count == 2)
        #expect(try await r.all()[a.id]?.root == Capture.rootPath(r.old))
    }

    @Test func switchingBackToAnEarlierFolderMakesItTheSaveFolderAgain() async throws {
        let r = try Roots()
        let a = try await r.saved("a.png", seed: 1)
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new))
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.new), to: Capture.rootPath(r.old))
        #expect(try await r.all()[a.id]?.root == nil)
        #expect(try await r.store.otherRoots().isEmpty)
    }

    @Test func unreadableRootIsSkippedAndNothingIsDeleted() async throws {
        let r = try Roots()
        let a = try await r.saved("2026/12/a.png", seed: 1)
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(r.new))
        // The old folder's drive is unplugged.
        try FileManager.default.removeItem(at: r.old)
        let oldSync = FolderSync(store: r.store, folder: r.old, isSaveFolder: false)
        let newSync = FolderSync(store: r.store, folder: r.new)
        #expect(try await oldSync.fullRescan() == { var s = FolderSync.Summary(); s.unreadable = true; return s }())
        #expect(try await newSync.fullRescan().deleted == 0)
        #expect(try await r.all()[a.id]?.deletedAt == nil)
        #expect(try await r.all()[a.id] != nil)

        // A save folder without read permission is skipped the same way.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: r.new.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: r.new.path) }
        let b = try await r.store.liveCaptures().count
        #expect(try await newSync.fullRescan() == { var s = FolderSync.Summary(); s.unreadable = true; return s }())
        #expect(try await r.store.liveCaptures().count == b)
    }

    @Test func nestedRootIsLeftToItsOwnSync() async throws {
        let r = try Roots()
        // The new save folder sits inside the old one.
        let inner = r.old.appendingPathComponent("Inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        _ = try await r.saved("a.png", seed: 1)
        try await r.store.switchSaveFolder(from: Capture.rootPath(r.old), to: Capture.rootPath(inner))
        try r.writePNG(inner.appendingPathComponent("2026/12/new.png"), seed: 2)
        let oldSync = FolderSync(store: r.store, folder: r.old, isSaveFolder: false, excluding: [r.old, inner])
        let innerSync = FolderSync(store: r.store, folder: inner, excluding: [r.old, inner])
        #expect(try await oldSync.fullRescan().imported == 0)
        #expect(try await innerSync.fullRescan().imported == 1)
        #expect(try await r.all().values.filter { $0.fileName == "new.png" }.map(\.root) == [nil])
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Int] = []
    func append(_ n: Int) { lock.withLock { list.append(n) } }
    var values: [Int] { lock.withLock { list } }
}
