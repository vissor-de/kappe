// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// File names from AI titles: "<title> 2026-12-07 at 11.05.32.png". Safe characters only, at most 80
/// characters for the title part, " 2", " 3"… when the name is taken.
public enum CaptureFileName {
    public static let maxTitleLength = 80

    /// The title made safe for a file name: no path separators, colons or control characters, no leading
    /// dots, single spaces, cut at a word to 80 characters. Nil when nothing is left.
    public static func sanitize(_ title: String) -> String? {
        let replaced = String(title.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { return " " }
            switch scalar {
            case "/", "\\", ":", "|": return "-"
            case "*", "?", "\"", "<", ">": return " "
            default: return Character(scalar)
            }
        })
        var text = replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let c = text.first, c == "." || c == "-" || c == " " { text.removeFirst() }
        if text.count > maxTitleLength {
            let prefix = String(text.prefix(maxTitleLength))
            if let space = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: space) >= maxTitleLength / 2 {
                text = String(prefix[..<space])
            } else {
                text = prefix
            }
        }
        while let c = text.last, c == "." || c == " " || c == "-" || c == "," { text.removeLast() }
        return text.isEmpty ? nil : text
    }

    /// "2026-12-07 at 11.05.32", as in Kappe's own file names.
    public static func dateStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: date)
    }

    /// "<title> 2026-12-07 at 11.05.32" without the extension or collision number.
    public static func base(title: String, date: Date, timeZone: TimeZone = .current) -> String? {
        guard let safe = sanitize(title) else { return nil }
        return "\(safe) \(dateStamp(date, timeZone: timeZone))"
    }

    /// Whether Kappe made this name for a capture taken at `date`: "Kappe <date>" or "<title> <date>",
    /// optionally with " 2"…, any extension. A name the user gave in Finder is never replaced.
    public static func isKappeName(_ fileName: String, date: Date, timeZone: TimeZone = .current) -> Bool {
        var stem = (fileName as NSString).deletingPathExtension
        if let space = stem.lastIndex(of: " "), let n = Int(stem[stem.index(after: space)...]), n >= 2 {
            stem = String(stem[..<space])
        }
        return stem.hasSuffix(" " + dateStamp(date, timeZone: timeZone)) && stem.count > dateStamp(date, timeZone: timeZone).count + 1
    }

    /// The first free name in `directory`: base.ext, base 2.ext, … The capture's own current name counts as free.
    public static func available(base: String, fileExtension: String, in directory: URL, current: String? = nil,
                                 exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> String {
        for n in 1...10_000 {
            let name = FileStore.fileName(base: base, index: n, fileExtension: fileExtension)
            if name == current || !exists(directory.appendingPathComponent(name)) { return name }
        }
        return FileStore.fileName(base: base, index: 10_001, fileExtension: fileExtension)
    }
}
