// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import KappeCore

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("KappeCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func makeDatabase() throws -> IndexDatabase {
    try IndexDatabase(url: temporaryDirectory().appendingPathComponent("index.sqlite"))
}

func sampleCapture(_ createdAt: Date, name: String = "Kappe 2026-12-07 at 11.05.32.png") -> Capture {
    Capture(
        fileName: name,
        relativePath: "2026/12/\(name)",
        createdAt: createdAt,
        width: 2880, height: 1800, scale: 2,
        sourceAppName: "Sample App", sourceBundleId: "com.example.sample"
    )
}

@Suite struct MigrationTests {
    @Test func migrationsCreateSchema() async throws {
        let db = try makeDatabase()
        try await db.writer.read { db in
            #expect(try db.tableExists("captures"))
            #expect(try db.tableExists("capture_text"))
            let columns = try db.columns(in: "captures").map(\.name)
            #expect(columns == [
                "id", "file_name", "relative_path", "created_at", "width", "height", "scale",
                "source_app_name", "source_bundle_id", "title", "note", "starred", "on_shelf",
                "text_status", "deleted_at",
                "text_attempts", "file_size", "file_mtime",   // v2
                "root",   // v3
                "edited_at",   // v4
                "ai_title", "ai_description", "ai_tags", "ai_model_version", "ai_generated_at",   // v5
                "found_in_folder",   // v8
            ])
            #expect(try db.tableExists("capture_meta"))
            let indexes = try db.indexes(on: "captures").map(\.name)
            #expect(indexes.contains("captures_created_at"))
            #expect(indexes.contains("captures_source_bundle_id"))
            #expect(indexes.contains("captures_root"))
        }
        let applied = try await db.writer.read { db in try IndexDatabase.migrator.appliedMigrations(db) }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8"])
    }

    @Test func reopeningIsANoOp() async throws {
        let url = try temporaryDirectory().appendingPathComponent("index.sqlite")
        _ = try IndexDatabase(url: url)
        let again = try IndexDatabase(url: url)
        let applied = try await again.writer.read { db in try IndexDatabase.migrator.appliedMigrations(db) }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8"])
    }

    @Test func defaultsApply() async throws {
        let db = try makeDatabase()
        try await db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO captures (id, file_name, relative_path, created_at, width, height, scale)
                VALUES ('x', 'a.png', 'a.png', '2026-12-07 11:05:32.000', 10, 10, 1)
                """)
            let row = try #require(try Row.fetchOne(db, sql: "SELECT starred, on_shelf, text_status FROM captures"))
            #expect(row["starred"] as Bool == false)
            #expect(row["on_shelf"] as Bool == true)
            #expect(row["text_status"] as String == "pending")
        }
    }

    @Test func fullTextSearchIgnoresDiacritics() async throws {
        let db = try makeDatabase()
        try await db.writer.write { db in
            try db.execute(sql: "INSERT INTO capture_text (capture_id, body) VALUES ('a', 'Café Zürich invoice')")
            try db.execute(sql: "INSERT INTO capture_text (capture_id, body) VALUES ('b', 'Something else')")
            let hits = try String.fetchAll(db, sql: "SELECT capture_id FROM capture_text WHERE capture_text MATCH 'cafe zurich'")
            #expect(hits == ["a"])
        }
    }
}

@Suite struct CaptureStoreTests {
    @Test func insertAndFetch() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let date = Date(timeIntervalSince1970: 1_796_000_000)
        let capture = sampleCapture(date)
        try await store.insert(capture)

        let fetched = try #require(try await store.capture(id: capture.id))
        #expect(fetched.id == capture.id)
        #expect(fetched.fileName == capture.fileName)
        #expect(fetched.relativePath == capture.relativePath)
        #expect(abs(fetched.createdAt.timeIntervalSince(date)) < 0.001)
        #expect(fetched.width == 2880 && fetched.height == 1800 && fetched.scale == 2)
        #expect(fetched.starred == false && fetched.onShelf == true && fetched.textStatus == .pending)
        #expect(try await store.capture(id: UUID()) == nil)
    }

    @Test func idIsStoredAsLowercaseText() async throws {
        let database = try makeDatabase()
        let store = CaptureStore(database: database)
        let capture = sampleCapture(Date())
        try await store.insert(capture)
        let stored = try await database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT id FROM captures WHERE typeof(id) = 'text'")
        }
        #expect(stored == capture.id.uuidString.lowercased())
    }

    @Test func recentIsNewestFirstAndSkipsDeleted() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let base = Date(timeIntervalSince1970: 1_796_000_000)
        let a = sampleCapture(base, name: "a.png")
        let b = sampleCapture(base.addingTimeInterval(60), name: "b.png")
        let c = sampleCapture(base.addingTimeInterval(120), name: "c.png")
        for capture in [a, b, c] { try await store.insert(capture) }

        #expect(try await store.recent(limit: 10).map(\.id) == [c.id, b.id, a.id])
        #expect(try await store.recent(limit: 2).map(\.id) == [c.id, b.id])

        try await store.markDeleted(id: b.id)
        #expect(try await store.recent(limit: 10).map(\.id) == [c.id, a.id])
        #expect(try await store.count() == 2)
        #expect(try await store.capture(id: b.id)?.deletedAt != nil)
    }

    @Test func starAndNote() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let capture = sampleCapture(Date())
        try await store.insert(capture)

        try await store.setStarred(id: capture.id, true)
        try await store.setNote(id: capture.id, "Checkout step 3")
        var fetched = try #require(try await store.capture(id: capture.id))
        #expect(fetched.starred && fetched.note == "Checkout step 3")

        try await store.setStarred(id: capture.id, false)
        try await store.setNote(id: capture.id, "   ")
        fetched = try #require(try await store.capture(id: capture.id))
        #expect(!fetched.starred && fetched.note == nil)
    }

    @Test func updatingUnknownIdThrows() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let id = UUID()
        await #expect(throws: CaptureStore.StoreError.notFound(id)) {
            try await store.setStarred(id: id, true)
        }
    }
}

@Suite struct ShelfQueryTests {
    @Test func onShelfIsNewestFirstAndSkipsOffShelfAndDeleted() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let base = Date(timeIntervalSince1970: 1_796_641_532)
        let old = sampleCapture(base, name: "a.png")
        let new = sampleCapture(base.addingTimeInterval(60), name: "b.png")
        var off = sampleCapture(base.addingTimeInterval(120), name: "c.png")
        off.onShelf = false
        let gone = sampleCapture(base.addingTimeInterval(180), name: "d.png")
        for c in [old, new, off, gone] { try await store.insert(c) }
        try await store.markDeleted(id: gone.id)

        #expect(try await store.onShelf().map(\.id) == [new.id, old.id])
    }

    @Test func clearTakesAllOffShelfButKeepsRows() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let base = Date(timeIntervalSince1970: 1_796_641_532)
        for i in 0..<3 { try await store.insert(sampleCapture(base.addingTimeInterval(Double(i)), name: "\(i).png")) }
        try await store.clearShelf()
        #expect(try await store.onShelf().isEmpty)
        #expect(try await store.count() == 3)
    }

    @Test func deleteRemovesFromShelf() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let c = sampleCapture(Date(timeIntervalSince1970: 1_796_641_532))
        try await store.insert(c)
        try await store.markDeleted(id: c.id)
        let row = try #require(try await store.capture(id: c.id))
        #expect(!row.onShelf)
        #expect(row.deletedAt != nil)
        #expect(try await store.onShelf().isEmpty)
    }

    @Test func setOnShelfPutsBack() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let c = sampleCapture(Date(timeIntervalSince1970: 1_796_641_532))
        try await store.insert(c)
        try await store.setOnShelf(id: c.id, false)
        #expect(try await store.onShelf().isEmpty)
        try await store.setOnShelf(id: c.id, true)
        #expect(try await store.onShelf().map(\.id) == [c.id])
    }
}

@Suite struct RootMigrationTests {
    /// An index from Phase 4 (v2) keeps its rows, recognised text and name search through the v3 rebuild.
    @Test func v2DataSurvivesV3() async throws {
        let url = try temporaryDirectory().appendingPathComponent("index.sqlite")
        do {
            let pool = try DatabasePool(path: url.path)
            try IndexDatabase.migrator.migrate(pool, upTo: "v2")
            try await pool.write { db in
                try db.execute(sql: """
                    INSERT INTO captures (id, file_name, relative_path, created_at, width, height, scale, title, note, text_status)
                    VALUES ('0a7f6f1e-0000-4000-8000-000000000001', 'Kappe a.png', '2026/12/Kappe a.png', '2026-12-07 10:00:00.000',
                            10, 10, 2, 'Quarterly invoice', 'for Café Müller', 'done');
                    INSERT INTO capture_text (capture_id, body) VALUES ('0a7f6f1e-0000-4000-8000-000000000001', 'Total due 120 EUR');
                    """)
            }
            try pool.close()
        }
        let db = try IndexDatabase(url: url)
        let store = CaptureStore(database: db)
        let rows = try await store.recent(limit: 10)
        #expect(rows.count == 1)
        #expect(rows.first?.root == nil)
        #expect(try await store.search("quarter").count == 1)
        #expect(try await store.search("cafe muller").count == 1)
        #expect(try await store.search("total").first?.snippet != nil)
        // The same path may now exist once per root, never twice in one.
        var other = rows[0]
        other.id = UUID()
        other.root = "/Volumes/Old/Kappe"
        try await store.insert(other)
        #expect(try await store.recent(limit: 10).count == 2)
        // Renaming still keeps name search in step (triggers recreated).
        try await db.writer.write { db in
            try db.execute(sql: "UPDATE captures SET title = 'Receipt' WHERE root IS NULL")
        }
        #expect(try await store.search("receipt").count == 1)
        #expect(try await store.search("quarterly").count == 1)   // the other root's copy
    }
}
