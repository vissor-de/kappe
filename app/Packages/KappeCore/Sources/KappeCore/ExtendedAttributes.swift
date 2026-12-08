// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Star and note mirrored onto the capture file as extended attributes, so they survive a rebuilt index.
public enum CaptureAttributes {
    public static let starredName = "pro.kappe.starred"
    public static let noteName = "pro.kappe.note"

    public struct Values: Equatable, Sendable {
        public var starred: Bool
        public var note: String?
        public init(starred: Bool, note: String?) {
            self.starred = starred
            self.note = note
        }
    }

    /// Starred: "1", removed when unstarred. Note: UTF-8, removed when empty.
    public static func write(_ values: Values, to url: URL) {
        if values.starred { set(starredName, Data("1".utf8), url) } else { remove(starredName, url) }
        let note = values.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if note.isEmpty { remove(noteName, url) } else { set(noteName, Data(values.note!.utf8), url) }
    }

    public static func read(from url: URL) -> Values {
        let starred = get(starredName, url).map { String(decoding: $0, as: UTF8.self) == "1" } ?? false
        let note = get(noteName, url).map { String(decoding: $0, as: UTF8.self) }
        return Values(starred: starred, note: note?.isEmpty == true ? nil : note)
    }

    // MARK: xattr

    static func get(_ name: String, _ url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let size = getxattr(path, name, nil, 0, 0, 0)
            guard size >= 0 else { return nil }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
            return read >= 0 ? data.prefix(read) : nil
        }
    }

    static func set(_ name: String, _ data: Data, _ url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = data.withUnsafeBytes { setxattr(path, name, $0.baseAddress, data.count, 0, 0) }
        }
    }

    static func remove(_ name: String, _ url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = removexattr(path, name, 0)
        }
    }
}
