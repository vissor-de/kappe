// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import KappeCore

/// Upgrades from the index versions no other test starts from: v1, v6 and v7, each with data.
@Suite struct MigrationGapTests {
    private func index(upTo version: String, _ fill: (Database) throws -> Void) throws -> URL {
        let url = try temporaryDirectory().appendingPathComponent("index.sqlite")
        let pool = try DatabasePool(path: url.path)
        try IndexDatabase.migrator.migrate(pool, upTo: version)
        try pool.write(fill)
        try pool.close()
        return url
    }

    /// v1 → current: existing captures become searchable by title, note, app and file name (capture_meta backfill).
    @Test func v1RowsAreSearchableAfterUpgrade() async throws {
        let url = try index(upTo: "v1") { db in
            try db.execute(sql: """
                INSERT INTO captures (id, file_name, relative_path, created_at, width, height, scale, source_app_name, title, note)
                VALUES ('0a7f6f1e-0000-4000-8000-000000000011', 'Kappe b.png', '2026/12/Kappe b.png', '2026-12-07 10:00:00.000',
                        10, 10, 2, 'Brannow', 'Roadmap draft', 'Tovrin review');
                """)
        }
        let store = CaptureStore(database: try IndexDatabase(url: url))
        #expect(try await store.search("roadmap").count == 1)
        #expect(try await store.search("tovrin").count == 1)
        #expect(try await store.search("brannow").count == 1)
        let row = try #require(try await store.recent(limit: 5).first)
        #expect(row.textStatus == .pending)
    }

    /// v6 → v7: a note changed after Keep as text without the clean-up counts as edited (kept by the cleanup);
    /// an untouched note and one only cleaned by Apple Intelligence do not.
    @Test func v6NotesGetTheEditedFlag() async throws {
        let url = try index(upTo: "v6") { db in
            try db.execute(sql: """
                INSERT INTO notes (id, capture_id, relative_path, title, created_at, modified_at, ai_cleaned) VALUES
                    ('n-edited', 'c-1', '2026/12/a.md', 'A', '2026-12-01 10:00:00.000', '2026-12-02 10:00:00.000', 0),
                    ('n-untouched', 'c-2', '2026/12/b.md', 'B', '2026-12-01 10:00:00.000', '2026-12-01 10:00:00.000', 0),
                    ('n-cleaned', 'c-3', '2026/12/c.md', 'C', '2026-12-01 10:00:00.000', '2026-12-03 10:00:00.000', 1);
                """)
        }
        let db = try IndexDatabase(url: url)
        let flags = try await db.writer.read { db in
            try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT id, user_edited FROM notes").map {
                ($0["id"] as String, $0["user_edited"] as Bool)
            })
        }
        #expect(flags == ["n-edited": true, "n-untouched": false, "n-cleaned": false])
    }

    /// v7 → v8: existing captures are not marked as found in the folder; the cleanup treats them as before.
    @Test func v7CapturesKeepTheirCleanupBehaviour() async throws {
        let url = try index(upTo: "v7") { db in
            try db.execute(sql: """
                INSERT INTO captures (id, file_name, relative_path, created_at, width, height, scale, on_shelf)
                VALUES ('0a7f6f1e-0000-4000-8000-000000000012', 'Kappe c.png', '2026/12/Kappe c.png', '2020-01-01 10:00:00.000', 10, 10, 2, 0);
                """)
        }
        let store = CaptureStore(database: try IndexDatabase(url: url))
        #expect(try await store.foundInFolder().isEmpty)
        #expect(try await store.cleanupCandidates(createdBefore: Date(), limit: 10).count == 1)
    }
}
