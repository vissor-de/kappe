// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// One row of the `notes` table: a Markdown file next to its capture's image (Phase 11, "Text").
/// The file is the source of truth; the row and `notes_fts` are an index of it.
public struct Note: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public var id: UUID
    /// The capture the note was kept from; nil once that capture is gone from the index.
    public var captureID: UUID?
    /// Path of the .md file relative to its root (the save folder when `root` is nil).
    public var relativePath: String
    public var root: String?
    /// From the body: the first "# " heading, else the first line (see NoteFile.title).
    public var title: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var deletedAt: Date?
    /// The Apple Intelligence clean-up made the body (Phase 11 step 2). Plain recognised text: false.
    public var aiCleaned: Bool
    /// File size and modification date at the last write or sync.
    public var fileSize: Int64?
    public var fileMtime: Double?

    public init(id: UUID = UUID(), captureID: UUID?, relativePath: String, root: String? = nil, title: String,
                createdAt: Date, modifiedAt: Date? = nil, deletedAt: Date? = nil, aiCleaned: Bool = false,
                fileSize: Int64? = nil, fileMtime: Double? = nil) {
        self.id = id
        self.captureID = captureID
        self.relativePath = relativePath
        self.root = root
        self.title = title
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt ?? createdAt
        self.deletedAt = deletedAt
        self.aiCleaned = aiCleaned
        self.fileSize = fileSize
        self.fileMtime = fileMtime
    }

    /// The note's file: under its own root, or under `saveFolder` when it has none.
    public func fileURL(saveFolder: URL) -> URL {
        let folder = root.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? saveFolder
        return folder.appendingPathComponent(relativePath)
    }

    /// The title to show: "Untitled" for an empty note.
    public var displayTitle: String { title.isEmpty ? "Untitled" : title }

    // MARK: GRDB

    public static let databaseTableName = "notes"
    public static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .lowercaseString
    }

    enum CodingKeys: String, CodingKey {
        case id
        case captureID = "capture_id"
        case relativePath = "relative_path"
        case root, title
        case createdAt = "created_at"
        case modifiedAt = "modified_at"
        case deletedAt = "deleted_at"
        case aiCleaned = "ai_cleaned"
        case fileSize = "file_size"
        case fileMtime = "file_mtime"
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let captureID = Column(CodingKeys.captureID)
        public static let createdAt = Column(CodingKeys.createdAt)
        public static let deletedAt = Column(CodingKeys.deletedAt)
        public static let root = Column(CodingKeys.root)
    }
}

/// A note for a list: the row plus what the list shows under the title.
public struct NoteSummary: Sendable, Equatable, Identifiable {
    public let note: Note
    /// The first line of the body after the title line, for the second line of a row (Text-light.png).
    public let preview: String
    /// The source capture's app, for "Brannow, today 10:40".
    public let appName: String?
    public var id: UUID { note.id }

    public init(note: Note, preview: String, appName: String?) {
        self.note = note
        self.preview = preview
        self.appName = appName
    }
}

/// A note search result; `snippet` marks the matches as SearchHit does.
public struct NoteHit: Sendable, Equatable {
    public let id: UUID
    public let snippet: String?
    public init(id: UUID, snippet: String?) {
        self.id = id
        self.snippet = snippet
    }
}

/// The note file format (docs/02-architecture.md, Text notes): a small front matter block with
/// `capture`, `app`, `created` and `title`, then the Markdown body. Kappe writes the front matter and
/// keeps `title` in step with the body; the body is what the user edits.
public enum NoteFile {
    public static let fileExtension = "md"
    /// Titles longer than this are cut (a pasted paragraph as the first line).
    public static let maxTitleLength = 120

    public struct Meta: Equatable, Sendable {
        public var capture: UUID?
        public var app: String?
        public var created: Date?
        public var title: String?
        public init(capture: UUID? = nil, app: String? = nil, created: Date? = nil, title: String? = nil) {
            self.capture = capture
            self.app = app
            self.created = created
            self.title = title
        }
    }

    public static func isNote(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == fileExtension
    }

    /// The note beside an image: same folder, same base name, ".md".
    public static func relativePath(forImage path: String) -> String {
        (path as NSString).deletingPathExtension + "." + fileExtension
    }

    /// The title of a body: its first "# " heading, else its first non-empty line, cut to 120 characters.
    public static func title(of body: String) -> String {
        let lines = body.components(separatedBy: .newlines)
        let raw: String
        if let heading = lines.first(where: { $0.hasPrefix("# ") }) {
            raw = String(heading.dropFirst(2))
        } else {
            raw = lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        }
        let title = raw.trimmingCharacters(in: .whitespaces)
        return title.count > maxTitleLength ? String(title.prefix(maxTitleLength - 1)) + "…" : title
    }

    /// The first non-empty line after the title's line, without Markdown markers, for list rows.
    public static func preview(of body: String) -> String {
        let title = title(of: body)
        var passedTitle = false
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if !passedTitle {
                let bare = trimmed.hasPrefix("# ") ? String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces) : trimmed
                if title.isEmpty || bare == title || title.hasSuffix("…") && bare.hasPrefix(String(title.dropLast())) {
                    passedTitle = true
                    continue
                }
            }
            return plain(trimmed)
        }
        return ""
    }

    /// The body as plain text for "Copy text": Markdown markers dropped line by line, table rows as
    /// comma-separated cells, table rule lines ("|---|---|") left out.
    public static func plainText(of body: String) -> String {
        body.components(separatedBy: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("|"), trimmed.allSatisfy({ "|-: ".contains($0) }) { return nil }
            return trimmed.isEmpty ? "" : plain(trimmed)
        }.joined(separator: "\n")
    }

    /// A line without leading Markdown markers ("## ", "- ", "1. ", "> ") and table pipes.
    public static func plain(_ line: String) -> String {
        var s = line
        while s.hasPrefix("#") { s.removeFirst() }
        for marker in ["- ", "* ", "+ ", "> "] where s.hasPrefix(marker) { s.removeFirst(2) }
        if let dot = s.firstIndex(of: "."), s[s.startIndex..<dot].allSatisfy(\.isNumber), !s[s.startIndex..<dot].isEmpty {
            s = String(s[s.index(after: dot)...])
        }
        if s.hasPrefix("|") {
            s = s.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Reading and writing

    private static let dateFormat: Date.ISO8601FormatStyle = .iso8601

    /// The file's text: front matter, a blank line, the body (ending with one newline).
    public static func format(body: String, meta: Meta) -> String {
        var lines = ["---"]
        if let capture = meta.capture { lines.append("capture: \(Capture.key(capture))") }
        if let app = meta.app, !app.isEmpty { lines.append("app: \(quoted(app))") }
        if let created = meta.created { lines.append("created: \(created.formatted(dateFormat))") }
        lines.append("title: \(quoted(meta.title ?? title(of: body)))")
        lines.append("---")
        var trimmed = body
        while trimmed.hasSuffix("\n") { trimmed.removeLast() }
        return lines.joined(separator: "\n") + "\n\n" + trimmed + "\n"
    }

    /// Front matter and body. A file without front matter (written by another app) is all body.
    public static func parse(_ text: String) -> (meta: Meta, body: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return (Meta(), normalized) }
        let rest = normalized.dropFirst(4)
        let end: Range<String.Index>?
        if rest.hasPrefix("---\n") || rest == "---" {
            end = rest.startIndex..<rest.index(rest.startIndex, offsetBy: 3)
        } else {
            end = rest.range(of: "\n---\n") ?? (rest.hasSuffix("\n---") ? rest.range(of: "\n---", options: .backwards) : nil)
        }
        guard let end else { return (Meta(), normalized) }
        var meta = Meta()
        for line in rest[rest.startIndex..<end.lowerBound].split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = unquoted(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            switch key {
            case "capture": meta.capture = UUID(uuidString: value)
            case "app": meta.app = value.isEmpty ? nil : value
            case "created": meta.created = try? Date(value, strategy: dateFormat)
            case "title": meta.title = value
            default: break
            }
        }
        var body = String(rest[end.upperBound...])
        if body.hasPrefix("\n") { body.removeFirst() }
        if body.hasPrefix("\n") { body.removeFirst() }   // the blank line Kappe writes
        if body.hasSuffix("\n") { body.removeLast() }
        return (meta, body)
    }

    /// Double quotes when the value would not read back as itself in YAML.
    static func quoted(_ value: String) -> String {
        let plain = value.range(of: ##"^[^\s"'#:\[\]{}&*!|>%@`,-][^"#:\[\]{}]*$"##, options: .regularExpression) != nil
            && !value.hasSuffix(" ")
        if plain { return value }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func unquoted(_ value: String) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            var out = ""
            var escape = false
            for ch in value.dropFirst().dropLast() {
                if escape {
                    out.append(ch)
                    escape = false
                } else if ch == "\\" {
                    escape = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return value
    }
}
