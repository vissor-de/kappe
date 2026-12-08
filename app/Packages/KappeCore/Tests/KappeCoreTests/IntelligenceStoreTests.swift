// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import KappeCore

@Suite struct IntelligenceMigrationTests {
    /// An index from Phase 6 (v4) keeps rows, text and name search; AI columns start empty and are searchable.
    @Test func v4DataSurvivesV5() async throws {
        let url = try temporaryDirectory().appendingPathComponent("index.sqlite")
        do {
            let pool = try DatabasePool(path: url.path)
            try IndexDatabase.migrator.migrate(pool, upTo: "v4")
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
        let row = try #require(try await store.recent(limit: 10).first)
        #expect(row.aiTitle == nil && row.aiDescription == nil && row.aiTags == nil && row.aiModelVersion == nil && row.aiGeneratedAt == nil)
        #expect(try await store.search("quarterly").count == 1)
        #expect(try await store.search("cafe").count == 1)
        #expect(try await store.search("total").first?.snippet != nil)

        try await store.setNaming(id: row.id, title: "Invoice table with totals", description: "A spreadsheet of invoices.",
                                  modelVersion: "test")
        #expect(try await store.search("spreadsheet").count == 1)
        #expect(try await store.search("totals").count == 1)
        let named = try #require(try await store.capture(id: row.id))
        #expect(named.title == "Quarterly invoice")   // the user's title is never touched
        #expect(named.aiTitle == "Invoice table with totals" && named.aiModelVersion == "test" && named.aiGeneratedAt != nil)
        #expect(named.displayTitle == "Quarterly invoice" && !named.showsAITitle)
        // Deleting the row still clears both search tables.
        try await db.writer.write { db in try db.execute(sql: "DELETE FROM captures") }
        #expect(try await store.search("spreadsheet").isEmpty)
    }
}

@Suite struct IntelligenceStoreTests {
    @Test func displayTitleOrder() {
        var c = sampleCapture(Date())
        #expect(c.displayTitle == nil && !c.showsAITitle)
        c.aiTitle = "Checkout flow, step 3"
        #expect(c.displayTitle == "Checkout flow, step 3" && c.showsAITitle)
        c.title = "My title"
        #expect(c.displayTitle == "My title" && !c.showsAITitle)
    }

    @Test func descriptionIsDroppedAfterAnEdit() {
        var c = sampleCapture(Date())
        c.aiDescription = "A form."
        #expect(c.currentAIDescription == nil)   // never generated
        c.aiGeneratedAt = Date(timeIntervalSince1970: 100)
        #expect(c.currentAIDescription == "A form.")
        c.editedAt = Date(timeIntervalSince1970: 200)
        #expect(c.currentAIDescription == nil)
    }

    @Test func nextNeedingNameIsNewestFirstAndSkips() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let old = sampleCapture(Date(timeIntervalSince1970: 1_000), name: "a.png")
        var mid = sampleCapture(Date(timeIntervalSince1970: 2_000), name: "b.png")
        mid.textStatus = .done
        let new = sampleCapture(Date(timeIntervalSince1970: 3_000), name: "c.png")
        var gone = sampleCapture(Date(timeIntervalSince1970: 4_000), name: "d.png")
        gone.deletedAt = Date()
        for c in [old, mid, new, gone] { try await store.insert(c) }

        #expect(try await store.nextNeedingName(textReady: false)?.id == new.id)
        #expect(try await store.nextNeedingName(textReady: true)?.id == mid.id)
        #expect(try await store.nextNeedingName(excluding: [new.id], textReady: false)?.id == mid.id)
        try await store.setNaming(id: new.id, title: "One two three", description: "Text.", modelVersion: "t")
        #expect(try await store.nextNeedingName(textReady: false)?.id == mid.id)
        #expect(try await !store.needsNaming(id: new.id))
        #expect(try await store.countNeedingNames() == 2)
        // An edit after naming asks for a new name.
        try await store.recordEdit(id: new.id, editedAt: Date().addingTimeInterval(60), size: 1, modified: 1, width: 1, height: 1)
        #expect(try await store.needsNaming(id: new.id))
    }

    @Test func recordRenameUpdatesPathAndStats() async throws {
        let store = CaptureStore(database: try makeDatabase())
        let c = sampleCapture(Date())
        try await store.insert(c)
        try await store.recordRename(id: c.id, relativePath: "2026/12/Login form 2026-12-07 at 11.05.32.png", size: 42, modified: 7)
        let row = try #require(try await store.capture(id: c.id))
        #expect(row.fileName == "Login form 2026-12-07 at 11.05.32.png")
        #expect(row.relativePath == "2026/12/Login form 2026-12-07 at 11.05.32.png")
        #expect(try await store.search("login").count == 1)
        let files = try await store.indexedFiles()
        #expect(files.first?.size == 42 && files.first?.modified == 7)
        await #expect(throws: CaptureStore.StoreError.self) {
            try await store.recordRename(id: UUID(), relativePath: "x.png", size: nil, modified: nil)
        }
    }
}
