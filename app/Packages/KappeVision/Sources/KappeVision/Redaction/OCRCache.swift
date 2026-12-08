// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore

/// Recognised lines with their line and word boxes, per capture, in
/// ~/Library/Caches/pro.kappe.Kappe/ocr/<id>.json. An entry belongs to one version of the image file
/// it was read from (size and modification date) and is ignored once that file changes.
public struct OCRCache: Sendable {
    /// Bumped when the entry layout changes; older entries are read again.
    public static let version = 2 // 2: tall images read in full-resolution strips

    public let directory: URL

    public static let `default` = OCRCache(directory: {
        Paths.caches.appendingPathComponent("ocr", isDirectory: true)
    }())

    public init(directory: URL) {
        self.directory = directory
    }

    struct Entry: Codable {
        var version: Int
        var size: Int64
        var modified: Double
        var lines: [TextRecognizer.Line]
    }

    public func url(id: UUID) -> URL {
        directory.appendingPathComponent(Capture.key(id) + ".json")
    }

    /// The cached lines, when there are some for this exact file.
    public func lines(id: UUID, source: URL) -> [TextRecognizer.Line]? {
        guard let data = try? Data(contentsOf: url(id: id)),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.version == Self.version, let stamp = Self.stamp(source),
              entry.size == stamp.size, entry.modified == stamp.modified else { return nil }
        return entry.lines
    }

    public func store(_ lines: [TextRecognizer.Line], id: UUID, source: URL) throws {
        guard let stamp = Self.stamp(source) else { return }
        try Paths.ensureDirectory(directory)
        let entry = Entry(version: Self.version, size: stamp.size, modified: stamp.modified, lines: lines)
        try JSONEncoder().encode(entry).write(to: url(id: id), options: .atomic)
    }

    public func remove(id: UUID) {
        try? FileManager.default.removeItem(at: url(id: id))
    }

    /// Removes the entries of captures no longer in the Library (deleted, cleaned up): they hold every line
    /// of recognised text, passwords and addresses included. Returns how many went.
    @discardableResult
    public func prune(keeping live: Set<UUID>) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), live.contains(id) else {
                try? FileManager.default.removeItem(at: file)
                removed += 1
                continue
            }
        }
        return removed
    }

    /// Cached lines, or `image` read now (off the main thread: Vision takes a while) and stored.
    public func lines(id: UUID, source: URL, image: CGImage) throws -> [TextRecognizer.Line] {
        if let cached = lines(id: id, source: source) { return cached }
        let lines = try TextRecognizer.recognizeLines(image)
        try? store(lines, id: id, source: source)
        return lines
    }

    /// Read from the file system each time (URL resource values are cached per URL).
    static func stamp(_ url: URL) -> (size: Int64, modified: Double)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return (size, modified.timeIntervalSince1970)
    }
}
