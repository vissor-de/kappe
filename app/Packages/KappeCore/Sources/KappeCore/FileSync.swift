// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What the index knows about a capture's file, for comparing against the save folder.
public struct IndexedFile: Sendable, Equatable {
    public let id: UUID
    public let relativePath: String
    public let size: Int64?
    public let modified: Double?   // seconds since 1970
    public let deleted: Bool

    public init(id: UUID, relativePath: String, size: Int64?, modified: Double?, deleted: Bool) {
        self.id = id
        self.relativePath = relativePath
        self.size = size
        self.modified = modified
        self.deleted = deleted
    }
}

/// Changes to bring the index in line with the save folder, written in one transaction.
public struct FileSyncChanges: Sendable, Equatable {
    public struct Move: Sendable, Equatable {
        public let id: UUID, relativePath: String, size: Int64, modified: Double
        public init(id: UUID, relativePath: String, size: Int64, modified: Double) {
            self.id = id; self.relativePath = relativePath; self.size = size; self.modified = modified
        }
    }

    public struct Stats: Sendable, Equatable {
        public let id: UUID, size: Int64, modified: Double
        /// The file's content changed (edited outside Kappe): its text is recognised again.
        public let contentChanged: Bool
        public init(id: UUID, size: Int64, modified: Double, contentChanged: Bool) {
            self.id = id; self.size = size; self.modified = modified; self.contentChanged = contentChanged
        }
    }

    /// A deleted row whose file is back at its path (restored from the Trash).
    public struct Restore: Sendable, Equatable {
        public let id: UUID, size: Int64, modified: Double, starred: Bool, note: String?
        public init(id: UUID, size: Int64, modified: Double, starred: Bool, note: String?) {
            self.id = id; self.size = size; self.modified = modified; self.starred = starred; self.note = note
        }
    }

    /// A new capture for a file the index did not know, with its file stats.
    public struct Import: Sendable, Equatable {
        public let capture: Capture, size: Int64, modified: Double
        public init(capture: Capture, size: Int64, modified: Double) {
            self.capture = capture; self.size = size; self.modified = modified
        }
    }

    public var moves: [Move] = []
    public var deletions: [UUID] = []
    public var stats: [Stats] = []
    public var restores: [Restore] = []
    public var imports: [Import] = []

    public init() {}

    public var isEmpty: Bool { moves.isEmpty && deletions.isEmpty && stats.isEmpty && restores.isEmpty && imports.isEmpty }
}
