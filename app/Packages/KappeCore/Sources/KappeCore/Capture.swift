// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// One row of the `captures` table.
public struct Capture: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public enum TextStatus: String, Codable, Sendable {
        case pending, done, failed
    }

    public var id: UUID
    public var fileName: String
    /// Path of the PNG relative to the save folder, e.g. "2026/12/Kappe 2026-12-07 at 11.05.32.png".
    public var relativePath: String
    public var createdAt: Date
    public var width: Int
    public var height: Int
    public var scale: Double
    public var sourceAppName: String?
    public var sourceBundleId: String?
    public var title: String?
    public var note: String?
    public var starred: Bool
    public var onShelf: Bool
    public var textStatus: TextStatus
    public var deletedAt: Date?
    /// The folder the file lives in, as an absolute path. Nil: the current save folder.
    /// Set for captures left in an earlier save folder ("Keep where they are").
    public var root: String?
    /// Last save in Kappe's editor; nil when never edited or reverted.
    public var editedAt: Date?
    /// Apple Intelligence title (Phase 10). Shown when there is no `title`; `title` always wins.
    public var aiTitle: String?
    /// Apple Intelligence description: one or two sentences for someone who cannot see the screen.
    public var aiDescription: String?
    /// Reserved; nothing writes tags (no design shows them).
    public var aiTags: String?
    /// The model that wrote `aiTitle` and `aiDescription`.
    public var aiModelVersion: String?
    public var aiGeneratedAt: Date?

    public init(
        id: UUID = UUID(),
        fileName: String,
        relativePath: String,
        createdAt: Date,
        width: Int,
        height: Int,
        scale: Double,
        sourceAppName: String? = nil,
        sourceBundleId: String? = nil,
        title: String? = nil,
        note: String? = nil,
        starred: Bool = false,
        onShelf: Bool = true,
        textStatus: TextStatus = .pending,
        deletedAt: Date? = nil,
        root: String? = nil,
        editedAt: Date? = nil,
        aiTitle: String? = nil,
        aiDescription: String? = nil,
        aiTags: String? = nil,
        aiModelVersion: String? = nil,
        aiGeneratedAt: Date? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.relativePath = relativePath
        self.createdAt = createdAt
        self.width = width
        self.height = height
        self.scale = scale
        self.sourceAppName = sourceAppName
        self.sourceBundleId = sourceBundleId
        self.title = title
        self.note = note
        self.starred = starred
        self.onShelf = onShelf
        self.textStatus = textStatus
        self.deletedAt = deletedAt
        self.root = root
        self.editedAt = editedAt
        self.aiTitle = aiTitle
        self.aiDescription = aiDescription
        self.aiTags = aiTags
        self.aiModelVersion = aiModelVersion
        self.aiGeneratedAt = aiGeneratedAt
    }

    /// The user's title, else the Apple Intelligence title; nil when there is neither.
    public var displayTitle: String? {
        if let title, !title.isEmpty { return title }
        if let aiTitle, !aiTitle.isEmpty { return aiTitle }
        return nil
    }

    /// True when the title shown is the Apple Intelligence one (the sparkle where the design shows it).
    public var showsAITitle: Bool {
        (title ?? "").isEmpty && !(aiTitle ?? "").isEmpty
    }

    /// The description to hand out: only when it was made from the image as it is now (an editor save
    /// after it was made means it may describe what was since hidden).
    public var currentAIDescription: String? {
        guard let aiDescription, !aiDescription.isEmpty, let made = aiGeneratedAt else { return nil }
        if let editedAt, editedAt > made { return nil }
        return aiDescription
    }

    /// How a folder is stored in the `root` column.
    public static func rootPath(_ folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    /// The capture's file: under its own root, or under `saveFolder` when it has none.
    public func fileURL(saveFolder: URL) -> URL {
        let folder = root.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? saveFolder
        return folder.appendingPathComponent(relativePath)
    }

    // MARK: GRDB

    public static let databaseTableName = "captures"
    /// Store UUIDs as lowercase TEXT, not GRDB's default 16-byte BLOB.
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .lowercaseString
    }

    enum CodingKeys: String, CodingKey {
        case id
        case fileName = "file_name"
        case relativePath = "relative_path"
        case createdAt = "created_at"
        case width, height, scale
        case sourceAppName = "source_app_name"
        case sourceBundleId = "source_bundle_id"
        case title, note, starred
        case onShelf = "on_shelf"
        case textStatus = "text_status"
        case deletedAt = "deleted_at"
        case root
        case editedAt = "edited_at"
        case aiTitle = "ai_title"
        case aiDescription = "ai_description"
        case aiTags = "ai_tags"
        case aiModelVersion = "ai_model_version"
        case aiGeneratedAt = "ai_generated_at"
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let createdAt = Column(CodingKeys.createdAt)
        public static let starred = Column(CodingKeys.starred)
        public static let note = Column(CodingKeys.note)
        public static let deletedAt = Column(CodingKeys.deletedAt)
        public static let onShelf = Column(CodingKeys.onShelf)
        public static let root = Column(CodingKeys.root)
        public static let aiGeneratedAt = Column(CodingKeys.aiGeneratedAt)
    }

    /// The id as stored in the database.
    public static func key(_ id: UUID) -> String { id.uuidString.lowercased() }
}
