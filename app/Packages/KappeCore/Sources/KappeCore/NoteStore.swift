// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// What the index knows about a note's file, for comparing against the folder.
public struct IndexedNote: Sendable, Equatable {
    public let id: UUID
    public let captureID: UUID?
    public let relativePath: String
    public let size: Int64?
    public let modified: Double?
    public let deleted: Bool

    public init(id: UUID, captureID: UUID?, relativePath: String, size: Int64?, modified: Double?, deleted: Bool) {
        self.id = id
        self.captureID = captureID
        self.relativePath = relativePath
        self.size = size
        self.modified = modified
        self.deleted = deleted
    }
}

/// Note changes from the folder sync, written in one transaction.
public struct NoteSyncChanges: Sendable, Equatable {
    /// The file changed (or came back): its title and body are read again.
    public struct Update: Sendable, Equatable {
        public let id: UUID, title: String, body: String, size: Int64, modified: Double
        public init(id: UUID, title: String, body: String, size: Int64, modified: Double) {
            self.id = id; self.title = title; self.body = body; self.size = size; self.modified = modified
        }
    }

    public var updates: [Update] = []
    public var deletions: [UUID] = []
    /// A deleted row whose file is back: updated and no longer deleted.
    public var restores: [Update] = []
    /// New .md files next to a known capture.
    public var inserts: [(note: Note, body: String)] = []

    public init() {}

    public var isEmpty: Bool { updates.isEmpty && deletions.isEmpty && restores.isEmpty && inserts.isEmpty }

    public static func == (a: NoteSyncChanges, b: NoteSyncChanges) -> Bool {
        a.updates == b.updates && a.deletions == b.deletions && a.restores == b.restores
            && a.inserts.map(\.note) == b.inserts.map(\.note) && a.inserts.map(\.body) == b.inserts.map(\.body)
    }
}

/// Notes in the index (Phase 11). The .md files are written by the app (NoteService), not here.
extension CaptureStore {
    /// A note Kappe just wrote. A deleted row for the same path is replaced.
    public func insertNote(_ note: Note, body: String) async throws {
        try await writer.write { db in
            try Self.insertNote(note, body: body, db: db)
        }
    }

    private static func insertNote(_ note: Note, body: String, db: Database) throws {
        let old = try String.fetchAll(db, sql: "SELECT id FROM notes WHERE relative_path = ? AND root IS ?",
                                      arguments: [note.relativePath, note.root])
        for id in old {
            try db.execute(sql: "DELETE FROM notes_fts WHERE note_id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id])
        }
        try note.insert(db)
        try db.execute(sql: "INSERT INTO notes_fts (note_id, title, body) VALUES (?, ?, ?)",
                       arguments: [Capture.key(note.id), note.title, body])
    }

    public func note(id: UUID) async throws -> Note? {
        try await writer.read { db in try Note.filter(Note.Columns.id == Capture.key(id)).fetchOne(db) }
    }

    /// The capture's note, if it has one that is not deleted (one note per capture).
    public func note(forCapture id: UUID) async throws -> Note? {
        try await writer.read { db in
            try Note.filter(Note.Columns.captureID == Capture.key(id) && Note.Columns.deletedAt == nil)
                .order(Note.Columns.createdAt.desc).fetchOne(db)
        }
    }

    public func noteBody(id: UUID) async throws -> String? {
        try await writer.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM notes_fts WHERE note_id = ?", arguments: [Capture.key(id)])
        }
    }

    /// Notes that are not deleted, newest first; `since` keeps those created at or after it.
    public func notes(limit: Int, since: Date? = nil) async throws -> [Note] {
        try await writer.read { db in
            var request = Note.filter(Note.Columns.deletedAt == nil)
            if let since { request = request.filter(Note.Columns.createdAt >= since) }
            return try request.order(Note.Columns.createdAt.desc).limit(limit).fetchAll(db)
        }
    }

    public func noteCount() async throws -> Int {
        try await writer.read { db in try Note.filter(Note.Columns.deletedAt == nil).fetchCount(db) }
    }

    /// The editor saved the file: new title and body, file stats so the sync sees no outside change.
    /// `aiCleaned` set: the Apple Intelligence clean-up wrote (true) or was undone (false).
    public func updateNote(id: UUID, title: String, body: String, modifiedAt: Date, size: Int64?, mtime: Double?,
                           aiCleaned: Bool? = nil) async throws {
        try await writer.write { db in
            // A save without `aiCleaned` is the user's (the editor); the clean-up passes it.
            try db.execute(sql: """
                UPDATE notes SET title = ?, modified_at = ?, file_size = ?, file_mtime = ?, ai_cleaned = IFNULL(?, ai_cleaned),
                    user_edited = CASE WHEN ? IS NULL THEN 1 ELSE user_edited END WHERE id = ?
                """, arguments: [title, modifiedAt, size, mtime, aiCleaned, aiCleaned, Capture.key(id)])
            if db.changesCount == 0 { throw StoreError.notFound(id) }
            try db.execute(sql: "UPDATE notes_fts SET title = ?, body = ? WHERE note_id = ?", arguments: [title, body, Capture.key(id)])
        }
    }

    /// Clean-up undone or redone in the editor (the body is saved separately).
    public func setNoteCleaned(id: UUID, _ cleaned: Bool) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE notes SET ai_cleaned = ? WHERE id = ?", arguments: [cleaned, Capture.key(id)])
        }
    }

    // MARK: Apple Intelligence clean-up (Phase 11 step 2)

    /// The SQL for notes the background clean-up may take: not cleaned, not deleted, never edited (still
    /// as Keep as text wrote them: modified when created) and not empty.
    private static let needsCleanup = """
        n.ai_cleaned = 0 AND n.deleted_at IS NULL AND n.modified_at = n.created_at
        AND EXISTS (SELECT 1 FROM notes_fts f WHERE f.note_id = n.id AND TRIM(f.body) <> '')
        """

    /// Whether the note may still be cleaned in the background (also checked right before writing).
    public func needsCleanup(id: UUID) async throws -> Bool {
        try await writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM notes n WHERE n.id = ? AND \(Self.needsCleanup))",
                              arguments: [Capture.key(id)]) ?? false
        }
    }

    /// The newest note the background clean-up should take next.
    public func nextNoteNeedingCleanup(excluding: Set<UUID> = []) async throws -> Note? {
        try await writer.read { db in
            let keys = excluding.map(Capture.key)
            let skip = keys.isEmpty ? "" : " AND n.id NOT IN (\(Array(repeating: "?", count: keys.count).joined(separator: ",")))"
            return try Note.fetchOne(db, sql: "SELECT n.* FROM notes n WHERE \(Self.needsCleanup)\(skip) ORDER BY n.created_at DESC LIMIT 1",
                                     arguments: StatementArguments(keys))
        }
    }

    public func countNotesNeedingCleanup() async throws -> Int {
        try await writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notes n WHERE \(Self.needsCleanup)") ?? 0
        }
    }

    /// The file went to the Trash. The row stays (deleted) so a file put back is recognised.
    public func markNoteDeleted(id: UUID, at date: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE notes SET deleted_at = ? WHERE id = ?", arguments: [date, Capture.key(id)])
        }
    }

    /// The note file was renamed with its capture (automatic names).
    public func moveNote(id: UUID, relativePath: String, size: Int64?, mtime: Double?) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE notes SET relative_path = ?, file_size = ?, file_mtime = ? WHERE id = ?",
                           arguments: [relativePath, size, mtime, Capture.key(id)])
        }
    }

    // MARK: Search

    /// Notes whose title or body match `text` (FTSQuery), newest first, with a body snippet.
    public func searchNotes(_ text: String) async throws -> [NoteHit] {
        guard let query = FTSQuery.make(text) else { return [] }
        return try await writer.read { db in
            let start = String(SearchHit.markStart), end = String(SearchHit.markEnd)
            let rows = try Row.fetchAll(db, sql: """
                WITH m AS MATERIALIZED (
                    SELECT note_id AS nid, snippet(notes_fts, 2, ?, ?, ?, 16) AS snip FROM notes_fts WHERE notes_fts MATCH ?
                )
                SELECT n.id AS id, m.snip AS snip FROM notes n JOIN m ON m.nid = n.id
                WHERE n.deleted_at IS NULL
                ORDER BY n.created_at DESC
                """, arguments: [start, end, SearchHit.ellipsis, query])
            return rows.compactMap { row in
                guard let idText: String = row["id"], let id = UUID(uuidString: idText) else { return nil }
                return NoteHit(id: id, snippet: row["snip"])
            }
        }
    }

    // MARK: Library

    /// Notes that are not deleted, newest first, with their preview line and source app; yields again
    /// whenever notes or captures change.
    public func observeNotes() -> AsyncThrowingStream<[NoteSummary], Error> {
        let observation = ValueObservation.tracking { db in try Self.summaries(db) }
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

    public func noteSummaries() async throws -> [NoteSummary] {
        try await writer.read { db in try Self.summaries(db) }
    }

    private static func summaries(_ db: Database) throws -> [NoteSummary] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT n.*, f.body AS body, c.source_app_name AS app FROM notes n
            LEFT JOIN notes_fts f ON f.note_id = n.id
            LEFT JOIN captures c ON c.id = n.capture_id
            WHERE n.deleted_at IS NULL
            ORDER BY n.created_at DESC
            """)
        return try rows.map { row in
            let note = try Note(row: row)
            let body: String = row["body"] ?? ""
            return NoteSummary(note: note, preview: NoteFile.preview(of: body), appName: row["app"])
        }
    }

    // MARK: Folder sync

    /// Every note row in one root (nil: the save folder), deleted ones included.
    public func indexedNotes(root: String? = nil) async throws -> [IndexedNote] {
        try await writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, capture_id, relative_path, file_size, file_mtime, deleted_at FROM notes WHERE root IS ?
                """, arguments: [root]).compactMap { row in
                guard let idText: String = row["id"], let id = UUID(uuidString: idText) else { return nil }
                let capture: String? = row["capture_id"]
                let deleted: Date? = row["deleted_at"]
                return IndexedNote(id: id, captureID: capture.flatMap(UUID.init(uuidString:)), relativePath: row["relative_path"],
                                   size: row["file_size"], modified: row["file_mtime"], deleted: deleted != nil)
            }
        }
    }

    /// Image paths of the captures in one root that are not deleted, and which of them have a note:
    /// for attaching a new .md file to the capture beside it.
    public func captureImagePaths(root: String? = nil) async throws -> (paths: [String: UUID], withNotes: Set<UUID>) {
        try await writer.read { db in
            var paths: [String: UUID] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, relative_path FROM captures WHERE root IS ? AND deleted_at IS NULL",
                                        arguments: [root]) {
                if let text: String = row["id"], let id = UUID(uuidString: text) { paths[row["relative_path"]] = id }
            }
            let noted = try String.fetchAll(db, sql: "SELECT capture_id FROM notes WHERE deleted_at IS NULL AND capture_id IS NOT NULL")
            return (paths, Set(noted.compactMap(UUID.init(uuidString:))))
        }
    }

    public func applyNotes(_ changes: NoteSyncChanges, at date: Date = Date()) async throws {
        guard !changes.isEmpty else { return }
        try await writer.write { db in
            let edited = Set(changes.updates.map(\.id))   // changed outside Kappe: the user's edit; a restore is not
            for update in changes.updates + changes.restores {
                try db.execute(sql: """
                    UPDATE notes SET title = ?, modified_at = ?, file_size = ?, file_mtime = ?, deleted_at = NULL,
                        user_edited = CASE WHEN ? THEN 1 ELSE user_edited END WHERE id = ?
                    """, arguments: [update.title, Date(timeIntervalSince1970: update.modified), update.size, update.modified,
                                     edited.contains(update.id), Capture.key(update.id)])
                try db.execute(sql: "DELETE FROM notes_fts WHERE note_id = ?", arguments: [Capture.key(update.id)])
                try db.execute(sql: "INSERT INTO notes_fts (note_id, title, body) VALUES (?, ?, ?)",
                               arguments: [Capture.key(update.id), update.title, update.body])
            }
            for id in changes.deletions {
                try db.execute(sql: "UPDATE notes SET deleted_at = ? WHERE id = ?", arguments: [date, Capture.key(id)])
            }
            for insert in changes.inserts {
                try Self.insertNote(insert.note, body: insert.body, db: db)
            }
        }
    }
}
