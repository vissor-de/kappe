// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// Reads and writes capture rows.
public struct CaptureStore: Sendable {
    public enum StoreError: Error, Equatable {
        case notFound(UUID)
    }

    let writer: any DatabaseWriter

    public init(database: IndexDatabase) {
        writer = database.writer
    }

    /// A file Kappe just wrote is new at its path (FileStore never overwrites), so any row the index
    /// still has for that path (deleted, or imported by the folder sync a moment earlier) is replaced.
    public func insert(_ capture: Capture) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM captures WHERE relative_path = ? AND root IS ?",
                           arguments: [capture.relativePath, capture.root])
            try capture.insert(db)
        }
    }

    public func capture(id: UUID) async throws -> Capture? {
        try await writer.read { db in
            try Capture.filter(Capture.Columns.id == Capture.key(id)).fetchOne(db)
        }
    }

    /// Newest first, deleted captures excluded.
    public func recent(limit: Int) async throws -> [Capture] {
        try await writer.read { db in
            try Capture
                .filter(Capture.Columns.deletedAt == nil)
                .order(Capture.Columns.createdAt.desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Newest first, deleted excluded, only those created at or after `since` when given.
    public func recent(limit: Int, since: Date?) async throws -> [Capture] {
        try await writer.read { db in
            var request = Capture.filter(Capture.Columns.deletedAt == nil)
            if let since { request = request.filter(Capture.Columns.createdAt >= since) }
            return try request.order(Capture.Columns.createdAt.desc).limit(limit).fetchAll(db)
        }
    }

    /// Starred captures, newest first, deleted excluded.
    public func starred(limit: Int) async throws -> [Capture] {
        try await writer.read { db in
            try Capture
                .filter(Capture.Columns.deletedAt == nil && Capture.Columns.starred == true)
                .order(Capture.Columns.createdAt.desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Several captures by id in one read, deleted ones left out, in the order of `ids`.
    public func captures(ids: [UUID]) async throws -> [Capture] {
        guard !ids.isEmpty else { return [] }
        let found = try await writer.read { db in
            try Capture.filter(ids.map(Capture.key).contains(Capture.Columns.id) && Capture.Columns.deletedAt == nil).fetchAll(db)
        }
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byID[$0] }
    }

    /// Number of captures that are not deleted.
    public func count() async throws -> Int {
        try await writer.read { db in
            try Capture.filter(Capture.Columns.deletedAt == nil).fetchCount(db)
        }
    }

    public func setStarred(id: UUID, _ starred: Bool) async throws {
        try await update(id) { [Capture.Columns.starred.set(to: starred)] }
    }

    /// Empty or whitespace-only notes are stored as NULL.
    public func setNote(id: UUID, _ note: String?) async throws {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty ?? true) ? nil : note
        try await update(id) { [Capture.Columns.note.set(to: value)] }
    }

    /// Deleted captures also leave the Shelf.
    public func markDeleted(id: UUID, at date: Date = Date()) async throws {
        try await update(id) { [Capture.Columns.deletedAt.set(to: date), Capture.Columns.onShelf.set(to: false)] }
    }

    /// Writes the capture's star and note onto its file (see CaptureAttributes).
    public func mirrorAttributes(id: UUID, folder: URL) async {
        guard let capture = try? await capture(id: id) else { return }
        let url = capture.fileURL(saveFolder: folder)
        CaptureAttributes.write(.init(starred: capture.starred, note: capture.note), to: url)
    }

    // MARK: Search

    /// Captures whose recognised text, title, note, app or file name, or whose kept text (Text note), match
    /// `text` (see FTSQuery), newest first, deleted ones excluded.
    public func search(_ text: String) async throws -> [SearchHit] {
        guard let query = FTSQuery.make(text) else { return [] }
        return try await writer.read { db in
            let start = String(SearchHit.markStart), end = String(SearchHit.markEnd)
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.id AS id, m.snip AS snip FROM captures c JOIN (
                    SELECT capture_id AS cid, snippet(capture_text, 1, ?, ?, ?, 16) AS snip FROM capture_text WHERE capture_text MATCH ?
                    UNION ALL
                    SELECT capture_id AS cid, NULL AS snip FROM capture_meta WHERE capture_meta MATCH ?
                    UNION ALL
                    SELECT (SELECT capture_id FROM notes WHERE id = note_id AND deleted_at IS NULL) AS cid,
                        snippet(notes_fts, 2, ?, ?, ?, 16) AS snip FROM notes_fts WHERE notes_fts MATCH ?
                ) m ON m.cid = c.id
                WHERE c.deleted_at IS NULL
                ORDER BY c.created_at DESC
                """, arguments: [start, end, SearchHit.ellipsis, query, query, start, end, SearchHit.ellipsis, query])
            var hits: [SearchHit] = []
            var index: [UUID: Int] = [:]
            for row in rows {
                guard let idText: String = row["id"], let id = UUID(uuidString: idText) else { continue }
                let snippet: String? = row["snip"]
                if let i = index[id] {
                    if hits[i].snippet == nil, snippet != nil { hits[i] = SearchHit(id: id, snippet: snippet) }
                } else {
                    index[id] = hits.count
                    hits.append(SearchHit(id: id, snippet: snippet))
                }
            }
            return hits
        }
    }

    /// The Library's search: the same matches as `search`, newest first, without snippets (making a
    /// snippet for each of 5,000 matches took most of the time). `matchedText` says whether the image text
    /// or the Text note matched; `snippets(_:for:)` makes the snippets of the results on screen.
    public func searchMatches(_ text: String) async throws -> [SearchHit] {
        guard let query = FTSQuery.make(text) else { return [] }
        return try await writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                WITH t AS MATERIALIZED (
                    SELECT capture_id AS cid FROM capture_text WHERE capture_text MATCH ?
                    UNION
                    SELECT n.capture_id AS cid FROM notes_fts f JOIN notes n ON n.id = f.note_id
                    WHERE notes_fts MATCH ? AND n.deleted_at IS NULL AND n.capture_id IS NOT NULL
                )
                SELECT id, id IN t AS matched FROM captures
                WHERE deleted_at IS NULL
                AND (id IN t OR id IN (SELECT capture_id FROM capture_meta WHERE capture_meta MATCH ?))
                ORDER BY created_at DESC
                """, arguments: [query, query, query])
            return rows.compactMap { row in
                guard let idText: String = row["id"], let id = UUID(uuidString: idText) else { return nil }
                return SearchHit(id: id, snippet: nil, matchedText: row["matched"])
            }
        }
    }

    /// Snippets of `text` in the image text (else the Text note) of `ids`, as `search` makes them.
    public func snippets(_ text: String, for ids: [UUID]) async throws -> [UUID: String] {
        guard let query = FTSQuery.make(text), !ids.isEmpty else { return [:] }
        return try await writer.read { db in
            let start = String(SearchHit.markStart), end = String(SearchHit.markEnd)
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            let keys = ids.map(Capture.key)
            var out: [UUID: String] = [:]
            let textRows = try Row.fetchAll(db, sql: """
                SELECT capture_id AS cid, snippet(capture_text, 1, ?, ?, ?, 16) AS snip FROM capture_text
                WHERE capture_text MATCH ? AND capture_id IN (\(marks))
                """, arguments: StatementArguments([start, end, SearchHit.ellipsis, query] + keys))
            for row in textRows {
                if let idText: String = row["cid"], let id = UUID(uuidString: idText), let snip: String = row["snip"] { out[id] = snip }
            }
            let missing = ids.filter { out[$0] == nil }.map(Capture.key)
            guard !missing.isEmpty else { return out }
            let noteRows = try Row.fetchAll(db, sql: """
                SELECT n.capture_id AS cid, snippet(notes_fts, 2, ?, ?, ?, 16) AS snip FROM notes_fts f JOIN notes n ON n.id = f.note_id
                WHERE notes_fts MATCH ? AND n.deleted_at IS NULL AND n.capture_id IN (\(Array(repeating: "?", count: missing.count).joined(separator: ",")))
                """, arguments: StatementArguments([start, end, SearchHit.ellipsis, query] + missing))
            for row in noteRows {
                if let idText: String = row["cid"], let id = UUID(uuidString: idText), let snip: String = row["snip"], out[id] == nil { out[id] = snip }
            }
            return out
        }
    }

    // MARK: Ask your library

    /// Distinct app names of captures that are not deleted (to spot app names in a question).
    public func appNames() async throws -> [String] {
        try await writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT DISTINCT source_app_name FROM captures
                WHERE deleted_at IS NULL AND source_app_name IS NOT NULL AND source_app_name != ''
                """)
        }
    }

    /// Ask's candidates: captures matching `match` (an FTS5 expression) in their recognised text (when
    /// `includeText`), their Text note, or in title, note, app name, AI title and AI description; best FTS rank first,
    /// newest first on ties. `from`/`to` (end exclusive) and `apps` filter. Without `match`, the newest
    /// captures within the filters. Deleted captures never come back.
    public func askCandidates(match: String?, from: Date? = nil, to: Date? = nil, apps: [String] = [],
                              includeText: Bool, limit: Int = 8) async throws -> [Capture] {
        try await writer.read { db in
            var filters = ["c.deleted_at IS NULL"]
            var filterArguments: [any DatabaseValueConvertible] = []
            if let from {
                filters.append("c.created_at >= ?")
                filterArguments.append(from)
            }
            if let to {
                filters.append("c.created_at < ?")
                filterArguments.append(to)
            }
            if !apps.isEmpty {
                filters.append("LOWER(c.source_app_name) IN (\(Array(repeating: "?", count: apps.count).joined(separator: ",")))")
                filterArguments.append(contentsOf: apps.map { $0.lowercased() })
            }
            let whereClause = filters.joined(separator: " AND ")
            guard let match else {
                return try Capture.fetchAll(db, sql: "SELECT c.* FROM captures c WHERE \(whereClause) ORDER BY c.created_at DESC LIMIT ?",
                                            arguments: StatementArguments(filterArguments + [limit]))
            }
            var parts: [String] = []
            var arguments: [any DatabaseValueConvertible] = []
            if includeText {
                parts.append("SELECT capture_id AS cid, bm25(capture_text) AS rank FROM capture_text WHERE capture_text MATCH ?")
                arguments.append(match)
            }
            // Materialised: a lone FTS subquery would be flattened into the join, where bm25() cannot run.
            parts.append("SELECT capture_id AS cid, bm25(capture_meta) AS rank FROM capture_meta WHERE capture_meta MATCH ?")
            arguments.append("{title note app ai_title ai_description} : (\(match))")
            // Text notes: the capture's kept text, edited by the user (always, it is not recognition).
            parts.append("""
                SELECT (SELECT capture_id FROM notes WHERE id = note_id AND deleted_at IS NULL) AS cid, bm25(notes_fts) AS rank
                FROM notes_fts WHERE notes_fts MATCH ?
                """)
            arguments.append(match)
            return try Capture.fetchAll(db, sql: """
                WITH m AS MATERIALIZED (\(parts.joined(separator: " UNION ALL ")))
                SELECT c.* FROM captures c JOIN m ON m.cid = c.id
                WHERE \(whereClause)
                GROUP BY c.id
                ORDER BY MIN(m.rank) ASC, c.created_at DESC
                LIMIT ?
                """, arguments: StatementArguments(arguments + filterArguments + [limit]))
        }
    }

    // MARK: Recognised text

    public func text(for id: UUID) async throws -> String? {
        try await writer.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM capture_text WHERE capture_id = ?", arguments: [Capture.key(id)])
        }
    }

    /// The newest capture still waiting for text recognition.
    public func nextPendingText() async throws -> Capture? {
        try await writer.read { db in
            try Capture
                .filter(Column("text_status") == Capture.TextStatus.pending.rawValue && Capture.Columns.deletedAt == nil)
                .order(Capture.Columns.createdAt.desc)
                .fetchOne(db)
        }
    }

    public func setRecognizedText(id: UUID, _ text: String) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM capture_text WHERE capture_id = ?", arguments: [Capture.key(id)])
            try db.execute(sql: "INSERT INTO capture_text (capture_id, body) VALUES (?, ?)", arguments: [Capture.key(id), text])
            try db.execute(sql: "UPDATE captures SET text_status = 'done' WHERE id = ?", arguments: [Capture.key(id)])
        }
    }

    /// Failed: no retry now; `retryFailedText()` gives it one more try on the next launch.
    public func markTextFailed(id: UUID) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE captures SET text_status = 'failed', text_attempts = text_attempts + 1 WHERE id = ?",
                           arguments: [Capture.key(id)])
        }
    }

    /// At launch: captures that failed once go back to pending; a second failure stays failed.
    @discardableResult
    public func retryFailedText() async throws -> Int {
        try await writer.write { db in
            try db.execute(sql: "UPDATE captures SET text_status = 'pending' WHERE text_status = 'failed' AND text_attempts < 2")
            return db.changesCount
        }
    }

    // MARK: Folder sync

    /// Every row's path and last known file stats in one root (nil: the save folder),
    /// deleted rows included (a file can come back).
    public func indexedFiles(root: String? = nil) async throws -> [IndexedFile] {
        try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, relative_path, file_size, file_mtime, deleted_at FROM captures WHERE root IS ?",
                             arguments: [root]).compactMap { row in
                guard let idText: String = row["id"], let id = UUID(uuidString: idText) else { return nil }
                let deleted: Date? = row["deleted_at"]
                return IndexedFile(id: id, relativePath: row["relative_path"], size: row["file_size"], modified: row["file_mtime"],
                                   deleted: deleted != nil)
            }
        }
    }

    /// Applies a sync of one root. Imports carry their root in `capture.root`.
    public func apply(_ changes: FileSyncChanges, at date: Date = Date()) async throws {
        guard !changes.isEmpty else { return }
        try await writer.write { db in
            for move in changes.moves {
                try db.execute(sql: """
                    UPDATE captures SET relative_path = ?, file_name = ?, file_size = ?, file_mtime = ? WHERE id = ?
                    """, arguments: [move.relativePath, (move.relativePath as NSString).lastPathComponent, move.size, move.modified,
                                     Capture.key(move.id)])
            }
            for id in changes.deletions {
                try db.execute(sql: "UPDATE captures SET deleted_at = ?, on_shelf = 0 WHERE id = ?", arguments: [date, Capture.key(id)])
            }
            for stats in changes.stats {
                if stats.contentChanged {
                    try db.execute(sql: "DELETE FROM capture_text WHERE capture_id = ?", arguments: [Capture.key(stats.id)])
                    try db.execute(sql: """
                        UPDATE captures SET file_size = ?, file_mtime = ?, text_status = 'pending', text_attempts = 0 WHERE id = ?
                        """, arguments: [stats.size, stats.modified, Capture.key(stats.id)])
                } else {
                    try db.execute(sql: "UPDATE captures SET file_size = ?, file_mtime = ? WHERE id = ?",
                                   arguments: [stats.size, stats.modified, Capture.key(stats.id)])
                }
            }
            for restore in changes.restores {
                try db.execute(sql: "DELETE FROM capture_text WHERE capture_id = ?", arguments: [Capture.key(restore.id)])
                try db.execute(sql: """
                    UPDATE captures SET deleted_at = NULL, file_size = ?, file_mtime = ?, starred = MAX(starred, ?), note = IFNULL(?, note),
                        text_status = 'pending', text_attempts = 0 WHERE id = ?
                    """, arguments: [restore.size, restore.modified, restore.starred, restore.note, Capture.key(restore.id)])
            }
            for item in changes.imports {
                // A path already indexed (Kappe saved it a moment ago) wins over the import.
                guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM captures WHERE relative_path = ? AND root IS ?",
                                       arguments: [item.capture.relativePath, item.capture.root]) == 0 else { continue }
                try item.capture.insert(db)
                try db.execute(sql: "UPDATE captures SET file_size = ?, file_mtime = ?, found_in_folder = 1 WHERE id = ?",
                               arguments: [item.size, item.modified, Capture.key(item.capture.id)])
            }
        }
    }

    // MARK: Editor

    /// The editor wrote a new rendering over the capture's file (or put the original back: `editedAt` nil).
    /// File stats are recorded so the folder sync sees no outside change; the text is read again.
    public func recordEdit(id: UUID, editedAt: Date?, size: Int64, modified: Double, width: Int, height: Int) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM capture_text WHERE capture_id = ?", arguments: [Capture.key(id)])
            try db.execute(sql: """
                UPDATE captures SET edited_at = ?, file_size = ?, file_mtime = ?, width = ?, height = ?,
                    text_status = 'pending', text_attempts = 0 WHERE id = ?
                """, arguments: [editedAt, size, modified, width, height, Capture.key(id)])
            if db.changesCount == 0 { throw StoreError.notFound(id) }
        }
    }

    // MARK: Apple Intelligence

    /// SQL for captures that need an AI title and description: never named, or edited since.
    static let needsNamingSQL = "deleted_at IS NULL AND (ai_generated_at IS NULL OR (edited_at IS NOT NULL AND edited_at > ai_generated_at))"

    /// Whether `id` still needs naming (not deleted, never named or edited since).
    public func needsNaming(id: UUID) async throws -> Bool {
        try await writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM captures WHERE id = ? AND \(Self.needsNamingSQL)",
                             arguments: [Capture.key(id)]) ?? 0 > 0
        }
    }

    /// The newest capture that needs naming, skipping `excluding` (failed this run). `textReady`: only
    /// captures whose text recognition has finished (done or failed).
    public func nextNeedingName(excluding: Set<UUID> = [], textReady: Bool) async throws -> Capture? {
        try await writer.read { db in
            var sql = "SELECT * FROM captures WHERE \(Self.needsNamingSQL)"
            if textReady { sql += " AND text_status != 'pending'" }
            var arguments: StatementArguments = []
            if !excluding.isEmpty {
                sql += " AND id NOT IN (\(Array(repeating: "?", count: excluding.count).joined(separator: ",")))"
                arguments = StatementArguments(excluding.map(Capture.key))
            }
            sql += " ORDER BY created_at DESC LIMIT 1"
            return try Capture.fetchOne(db, sql: sql, arguments: arguments)
        }
    }

    /// Captures that still need naming (logs).
    public func countNeedingNames() async throws -> Int {
        try await writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM captures WHERE \(Self.needsNamingSQL)") ?? 0
        }
    }

    /// Stores a generated title and description. `title` (the user's) is never touched.
    public func setNaming(id: UUID, title: String, description: String, modelVersion: String, at date: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE captures SET ai_title = ?, ai_description = ?, ai_model_version = ?, ai_generated_at = ? WHERE id = ?
                """, arguments: [title, description, modelVersion, date, Capture.key(id)])
            if db.changesCount == 0 { throw StoreError.notFound(id) }
        }
    }

    /// Kappe renamed the capture's file. The new path and file stats are recorded so the folder sync
    /// sees no outside change.
    public func recordRename(id: UUID, relativePath: String, size: Int64?, modified: Double?) async throws {
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE captures SET relative_path = ?, file_name = ?, file_size = IFNULL(?, file_size),
                    file_mtime = IFNULL(?, file_mtime) WHERE id = ?
                """, arguments: [relativePath, (relativePath as NSString).lastPathComponent, size, modified, Capture.key(id)])
            if db.changesCount == 0 { throw StoreError.notFound(id) }
        }
    }

    // MARK: Capture roots

    /// Earlier save folders that still hold captures that are not deleted.
    public func otherRoots() async throws -> [String] {
        try await writer.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT root FROM captures WHERE root IS NOT NULL AND deleted_at IS NULL ORDER BY root")
        }
    }

    /// Captures that are not deleted and live in the current save folder.
    public func countInSaveFolder() async throws -> Int {
        try await writer.read { db in
            try Capture.filter(Capture.Columns.deletedAt == nil && Capture.Columns.root == nil).fetchCount(db)
        }
    }

    /// Captures that are not deleted, in every root.
    public func liveCaptures() async throws -> [Capture] {
        try await writer.read { db in
            try Capture.filter(Capture.Columns.deletedAt == nil).order(Capture.Columns.createdAt.desc).fetchAll(db)
        }
    }

    /// The save folder changes from `oldFolder` to `newFolder` (absolute paths).
    /// Rows of the old folder keep working from there; `moved` lists captures whose files now sit
    /// in the new folder at the given relative path. Rows already rooted in the new folder lose their root.
    /// `movedNotes`: captures whose Text note moved with them (to the new image's base name + ".md").
    public func switchSaveFolder(from oldFolder: String, to newFolder: String,
                                 moved: [(id: UUID, relativePath: String)] = [], movedNotes: Set<UUID> = []) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE captures SET root = ? WHERE root IS NULL", arguments: [oldFolder])
            try db.execute(sql: "UPDATE notes SET root = ? WHERE root IS NULL", arguments: [oldFolder])
            for move in moved where movedNotes.contains(move.id) {
                try db.execute(sql: "UPDATE notes SET root = NULL, relative_path = ? WHERE capture_id = ? AND deleted_at IS NULL",
                               arguments: [NoteFile.relativePath(forImage: move.relativePath), Capture.key(move.id)])
            }
            try db.execute(sql: "UPDATE notes SET root = NULL WHERE root = ?", arguments: [newFolder])
            for move in moved {
                try db.execute(sql: "UPDATE captures SET root = NULL, relative_path = ?, file_name = ? WHERE id = ?",
                               arguments: [move.relativePath, (move.relativePath as NSString).lastPathComponent,
                                           Capture.key(move.id)])
            }
            try db.execute(sql: "UPDATE captures SET root = NULL WHERE root = ?", arguments: [newFolder])
        }
    }

    // MARK: Library

    /// Every capture that is not deleted, newest first; yields again whenever the captures table changes.
    public func observeLibrary() -> AsyncThrowingStream<[Capture], Error> {
        let observation = ValueObservation.tracking { db in
            try Capture
                .filter(Capture.Columns.deletedAt == nil)
                .order(Capture.Columns.createdAt.desc)
                .fetchAll(db)
        }
        // Writes that change nothing the Library shows (file stats recorded by the folder sync, rows of
        // deleted captures) do not reach the main thread again.
        .removeDuplicates()
        let writer = writer
        return AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: writer,
                scheduling: .async(onQueue: .global(qos: .userInitiated)),
                onError: { continuation.finish(throwing: $0) },
                onChange: { continuation.yield($0) })
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }

    // MARK: Shelf

    /// Captures on the Shelf, newest first, deleted ones excluded.
    public func onShelf() async throws -> [Capture] {
        try await writer.read { db in
            try Capture
                .filter(Capture.Columns.onShelf == true && Capture.Columns.deletedAt == nil)
                .order(Capture.Columns.createdAt.desc)
                .fetchAll(db)
        }
    }

    /// Takes every capture off the Shelf. Files and rows stay.
    public func clearShelf() async throws {
        _ = try await writer.write { db in
            try Capture.filter(Capture.Columns.onShelf == true).updateAll(db, [Capture.Columns.onShelf.set(to: false)])
        }
    }

    public func setOnShelf(id: UUID, _ onShelf: Bool) async throws {
        try await update(id) { [Capture.Columns.onShelf.set(to: onShelf)] }
    }

    private func update(_ id: UUID, _ assignments: @escaping @Sendable () -> [ColumnAssignment]) async throws {
        let changed = try await writer.write { db in
            try Capture.filter(Capture.Columns.id == Capture.key(id)).updateAll(db, assignments())
        }
        if changed == 0 { throw StoreError.notFound(id) }
    }
}
