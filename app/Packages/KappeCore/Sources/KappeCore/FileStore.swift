// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Writes capture files into the library folder: <save folder>/YYYY/MM/Kappe YYYY-MM-DD at HH.MM.SS.png
public struct FileStore: Sendable {
    public let folder: URL
    public let timeZone: TimeZone

    public init(folder: URL, timeZone: TimeZone = .current) {
        self.folder = folder
        self.timeZone = timeZone
    }

    /// Writes PNG data and returns the path relative to `folder`.
    /// If the name is taken, appends " 2", " 3", ... Never overwrites an existing file.
    public func writePNG(_ data: Data, capturedAt date: Date = Date()) throws -> String {
        try write(data, fileExtension: "png", capturedAt: date)
    }

    /// Writes image data with the given extension ("png", "jpg") and returns the relative path.
    public func write(_ data: Data, fileExtension: String, capturedAt date: Date = Date()) throws -> String {
        let subfolder = subfolderPath(for: date)
        let directory = folder.appendingPathComponent(subfolder, isDirectory: true)
        try Paths.ensureDirectory(directory)

        let base = baseName(for: date)
        for n in 1...10_000 {
            let name = Self.fileName(base: base, index: n, fileExtension: fileExtension)
            let url = directory.appendingPathComponent(name)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return subfolder + "/" + name
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: directory.path])
    }

    /// "Kappe 2026-12-07 at 11.05.32"
    public func baseName(for date: Date) -> String {
        "Kappe " + formatter("yyyy-MM-dd 'at' HH.mm.ss").string(from: date)
    }

    /// "2026/12"
    public func subfolderPath(for date: Date) -> String {
        formatter("yyyy/MM").string(from: date)
    }

    /// Index 1 is the plain name; 2 and up get " 2", " 3", ...
    public static func fileName(base: String, index: Int, fileExtension: String = "png") -> String {
        index == 1 ? "\(base).\(fileExtension)" : "\(base) \(index).\(fileExtension)"
    }

    private func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }
}
