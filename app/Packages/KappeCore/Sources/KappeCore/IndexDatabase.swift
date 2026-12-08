// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// The capture index: ~/Library/Application Support/Kappe/index.sqlite.
/// The library folder is the source of truth; this database is a cache that can be rebuilt.
public final class IndexDatabase: Sendable {
    public let writer: any DatabaseWriter

    /// Opens (and migrates) the database at `url` through a DatabasePool.
    public init(url: URL) throws {
        try Paths.ensureDirectory(url.deletingLastPathComponent())
        var config = Configuration()
        config.foreignKeysEnabled = true
        writer = try DatabasePool(path: url.path, configuration: config)
        try Self.migrator.migrate(writer)
    }

    /// Opens an existing index strictly read-only (kappe-mcp): no migration, no writes, safe while the app
    /// writes in WAL mode. Throws `IndexDatabase.ReadOnlyError.missing` when there is no index yet.
    public init(readOnly url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw ReadOnlyError.missing(url.path) }
        var config = Configuration()
        config.readonly = true
        writer = try DatabasePool(path: url.path, configuration: config)
    }

    public enum ReadOnlyError: Error, Equatable {
        case missing(String)
    }

    /// Opens the default index in Application Support.
    public static func openDefault() throws -> IndexDatabase {
        try IndexDatabase(url: Paths.indexDatabase)
    }

    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "captures") { t in
                t.primaryKey("id", .text)                      // UUID, lowercase string
                t.column("file_name", .text).notNull()
                t.column("relative_path", .text).notNull().unique()  // relative to the save folder
                t.column("created_at", .datetime).notNull()
                t.column("width", .integer).notNull()
                t.column("height", .integer).notNull()
                t.column("scale", .double).notNull()
                t.column("source_app_name", .text)
                t.column("source_bundle_id", .text)
                t.column("title", .text)
                t.column("note", .text)
                t.column("starred", .boolean).notNull().defaults(to: false)
                t.column("on_shelf", .boolean).notNull().defaults(to: true)
                t.column("text_status", .text).notNull().defaults(to: "pending")
                t.column("deleted_at", .datetime)
            }
            try db.create(index: "captures_created_at", on: "captures", columns: ["created_at"])
            try db.create(index: "captures_source_bundle_id", on: "captures", columns: ["source_bundle_id"])

            try db.execute(sql: """
                CREATE VIRTUAL TABLE capture_text USING fts5(
                    capture_id UNINDEXED,
                    body,
                    tokenize = 'unicode61 remove_diacritics 2'
                )
                """)
        }
        // Phase 4 step 2: search across names and notes, recognition retries, folder sync.
        migrator.registerMigration("v2") { db in
            // One retry on the next launch after a failed recognition.
            try db.alter(table: "captures") { t in
                t.add(column: "text_attempts", .integer).notNull().defaults(to: 0)
                // File size and modification date at the last sync (rescans compare these, no hashing).
                t.add(column: "file_size", .integer)
                t.add(column: "file_mtime", .double)
            }
            // Title, note, app and file name, kept in step with `captures` by triggers.
            // Rows share the captures rowid, so updates and deletes find them directly.
            try db.execute(sql: """
                CREATE VIRTUAL TABLE capture_meta USING fts5(
                    capture_id UNINDEXED,
                    title, note, app, file,
                    tokenize = 'unicode61 remove_diacritics 2'
                );
                INSERT INTO capture_meta (rowid, capture_id, title, note, app, file)
                    SELECT rowid, id, title, note, source_app_name, file_name FROM captures;
                CREATE TRIGGER captures_meta_insert AFTER INSERT ON captures BEGIN
                    INSERT INTO capture_meta (rowid, capture_id, title, note, app, file)
                    VALUES (new.rowid, new.id, new.title, new.note, new.source_app_name, new.file_name);
                END;
                CREATE TRIGGER captures_meta_update AFTER UPDATE OF title, note, source_app_name, file_name ON captures BEGIN
                    DELETE FROM capture_meta WHERE rowid = old.rowid;
                    INSERT INTO capture_meta (rowid, capture_id, title, note, app, file)
                    VALUES (new.rowid, new.id, new.title, new.note, new.source_app_name, new.file_name);
                END;
                CREATE TRIGGER captures_meta_delete AFTER DELETE ON captures BEGIN
                    DELETE FROM capture_meta WHERE rowid = old.rowid;
                    DELETE FROM capture_text WHERE capture_id = old.id;
                END;
                """)
        }
        // Phase 5: captures can live in more than one folder ("Keep where they are" when the save
        // folder changes). NULL means the current save folder; otherwise the absolute folder path.
        // The same relative path can now exist once per folder, so the table is rebuilt with the
        // path unique per root instead of globally. Rowids are kept: capture_meta rows point at them.
        migrator.registerMigration("v3") { db in
            try db.execute(sql: """
                CREATE TABLE captures_v3 (
                    id TEXT NOT NULL PRIMARY KEY,
                    file_name TEXT NOT NULL,
                    relative_path TEXT NOT NULL,
                    created_at DATETIME NOT NULL,
                    width INTEGER NOT NULL,
                    height INTEGER NOT NULL,
                    scale DOUBLE NOT NULL,
                    source_app_name TEXT,
                    source_bundle_id TEXT,
                    title TEXT,
                    note TEXT,
                    starred BOOLEAN NOT NULL DEFAULT 0,
                    on_shelf BOOLEAN NOT NULL DEFAULT 1,
                    text_status TEXT NOT NULL DEFAULT 'pending',
                    deleted_at DATETIME,
                    text_attempts INTEGER NOT NULL DEFAULT 0,
                    file_size INTEGER,
                    file_mtime DOUBLE,
                    root TEXT
                );
                INSERT INTO captures_v3 (rowid, id, file_name, relative_path, created_at, width, height, scale,
                    source_app_name, source_bundle_id, title, note, starred, on_shelf, text_status, deleted_at,
                    text_attempts, file_size, file_mtime)
                SELECT rowid, id, file_name, relative_path, created_at, width, height, scale,
                    source_app_name, source_bundle_id, title, note, starred, on_shelf, text_status, deleted_at,
                    text_attempts, file_size, file_mtime FROM captures;
                DROP TABLE captures;
                ALTER TABLE captures_v3 RENAME TO captures;
                CREATE INDEX captures_created_at ON captures(created_at);
                CREATE INDEX captures_source_bundle_id ON captures(source_bundle_id);
                CREATE INDEX captures_root ON captures(root);
                CREATE UNIQUE INDEX captures_root_path ON captures(IFNULL(root, ''), relative_path);
                CREATE TRIGGER captures_meta_insert AFTER INSERT ON captures BEGIN
                    INSERT INTO capture_meta (rowid, capture_id, title, note, app, file)
                    VALUES (new.rowid, new.id, new.title, new.note, new.source_app_name, new.file_name);
                END;
                CREATE TRIGGER captures_meta_update AFTER UPDATE OF title, note, source_app_name, file_name ON captures BEGIN
                    DELETE FROM capture_meta WHERE rowid = old.rowid;
                    INSERT INTO capture_meta (rowid, capture_id, title, note, app, file)
                    VALUES (new.rowid, new.id, new.title, new.note, new.source_app_name, new.file_name);
                END;
                CREATE TRIGGER captures_meta_delete AFTER DELETE ON captures BEGIN
                    DELETE FROM capture_meta WHERE rowid = old.rowid;
                    DELETE FROM capture_text WHERE capture_id = old.id;
                END;
                """)
        }
        // Phase 6: when the capture was last edited in Kappe's editor (NULL: never, or reverted).
        migrator.registerMigration("v4") { db in
            try db.alter(table: "captures") { t in
                t.add(column: "edited_at", .datetime)
            }
        }
        // Phase 10: Apple Intelligence names and descriptions. ai_tags is reserved (nothing writes it).
        // capture_meta gains the AI title and description so search finds them; an FTS5 table cannot
        // gain columns, so it is rebuilt with new triggers (rowids still shared with captures).
        migrator.registerMigration("v5") { db in
            try db.alter(table: "captures") { t in
                t.add(column: "ai_title", .text)
                t.add(column: "ai_description", .text)
                t.add(column: "ai_tags", .text)
                t.add(column: "ai_model_version", .text)
                t.add(column: "ai_generated_at", .datetime)
            }
            try db.execute(sql: """
                DROP TRIGGER captures_meta_insert;
                DROP TRIGGER captures_meta_update;
                DROP TRIGGER captures_meta_delete;
                DROP TABLE capture_meta;
                CREATE VIRTUAL TABLE capture_meta USING fts5(
                    capture_id UNINDEXED,
                    title, note, app, file, ai_title, ai_description,
                    tokenize = 'unicode61 remove_diacritics 2'
                );
                INSERT INTO capture_meta (rowid, capture_id, title, note, app, file, ai_title, ai_description)
                    SELECT rowid, id, title, note, source_app_name, file_name, ai_title, ai_description FROM captures;
                CREATE TRIGGER captures_meta_insert AFTER INSERT ON captures BEGIN
                    INSERT INTO capture_meta (rowid, capture_id, title, note, app, file, ai_title, ai_description)
                    VALUES (new.rowid, new.id, new.title, new.note, new.source_app_name, new.file_name, new.ai_title, new.ai_description);
                END;
                CREATE TRIGGER captures_meta_update
                AFTER UPDATE OF title, note, source_app_name, file_name, ai_title, ai_description ON captures BEGIN
                    DELETE FROM capture_meta WHERE rowid = old.rowid;
                    INSERT INTO capture_meta (rowid, capture_id, title, note, app, file, ai_title, ai_description)
                    VALUES (new.rowid, new.id, new.title, new.note, new.source_app_name, new.file_name, new.ai_title, new.ai_description);
                END;
                CREATE TRIGGER captures_meta_delete AFTER DELETE ON captures BEGIN
                    DELETE FROM capture_meta WHERE rowid = old.rowid;
                    DELETE FROM capture_text WHERE capture_id = old.id;
                END;
                """)
        }
        // Phase 11: Text. Notes are Markdown files next to their capture's image; this indexes them.
        // file_size and file_mtime let the folder sync see a note changed outside Kappe (as for captures).
        // notes_fts holds the title and body for search; its rows are written by CaptureStore with the notes.
        migrator.registerMigration("v6") { db in
            try db.create(table: "notes") { t in
                t.primaryKey("id", .text)                      // UUID, lowercase string
                t.column("capture_id", .text)                  // nullable: a note may outlive its capture
                t.column("relative_path", .text).notNull()
                t.column("root", .text)
                t.column("title", .text).notNull().defaults(to: "")
                t.column("created_at", .datetime).notNull()
                t.column("modified_at", .datetime).notNull()
                t.column("deleted_at", .datetime)
                t.column("ai_cleaned", .boolean).notNull().defaults(to: false)
                t.column("file_size", .integer)
                t.column("file_mtime", .double)
            }
            try db.execute(sql: """
                CREATE INDEX notes_capture_id ON notes(capture_id);
                CREATE INDEX notes_created_at ON notes(created_at);
                CREATE UNIQUE INDEX notes_root_path ON notes(IFNULL(root, ''), relative_path);
                CREATE VIRTUAL TABLE notes_fts USING fts5(
                    note_id UNINDEXED,
                    title, body,
                    tokenize = 'unicode61 remove_diacritics 2'
                );
                """)
        }
        // Phase 13: auto cleanup keeps a capture whose Text note the user edited. `user_edited` is set by
        // edits in Kappe's editor and changes made to the file outside Kappe, not by the Apple Intelligence
        // clean-up. Existing notes count as edited when they changed after Keep as text without the clean-up.
        migrator.registerMigration("v7") { db in
            try db.alter(table: "notes") { t in
                t.add(column: "user_edited", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "UPDATE notes SET user_edited = 1 WHERE modified_at <> created_at AND ai_cleaned = 0")
        }
        // 1.0 audit: images Kappe found in a capture folder (it did not take them) are never cleaned up, so
        // choosing ~/Desktop or ~/Pictures as the save folder cannot send the user's own images to the Trash.
        // Rows from before cannot be told apart; they keep the old behaviour.
        migrator.registerMigration("v8") { db in
            try db.alter(table: "captures") { t in
                t.add(column: "found_in_folder", .boolean).notNull().defaults(to: false)
            }
        }
        return migrator
    }
}
