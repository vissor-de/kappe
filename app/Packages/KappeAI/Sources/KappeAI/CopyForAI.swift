// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import UniformTypeIdentifiers

/// Copy for AI (docs/02-architecture.md, "Copy for AI"): a PNG whose long edge is at most the Copy for AI
/// size setting (1568 px by default, never upscaled), written to ~/Library/Caches/pro.kappe.Kappe/ai/ and
/// put on the clipboard as image data plus that file's URL, one pasteboard item per image.
/// Used by the Shelf, the Library and the editor (the editor passes its live render).
public enum CopyForAI {
    public static let defaultMaxEdge = ImageDownscale.defaultMaxEdge
    /// More than this many captures at once is refused.
    public static let maxItems = 10
    /// Files in the folder older than this are removed at launch.
    public static let maxAge: TimeInterval = 24 * 60 * 60

    /// ~/Library/Caches/pro.kappe.Kappe/ai/
    public static var folder: URL {
        Paths.caches.appendingPathComponent("ai", isDirectory: true)
    }

    public enum Failure: Error, Equatable {
        case tooMany(Int)
        case unreadable(String)
        case encodingFailed
    }

    /// The error message of the design's error toast.
    public static let tooManyMessage = "Copy for AI works with up to \(maxItems) captures"

    /// Throws `.tooMany` for more than `maxItems`.
    public static func checkCount(_ count: Int) throws {
        if count > maxItems { throw Failure.tooMany(count) }
    }

    // MARK: Size

    /// See KappeCore's ImageDownscale, shared with kappe-mcp.
    public static func targetSize(width: Int, height: Int, maxEdge: Int) -> (width: Int, height: Int) {
        ImageDownscale.targetSize(width: width, height: height, maxEdge: maxEdge)
    }

    public static func downscale(_ image: CGImage, maxEdge: Int) -> CGImage? {
        ImageDownscale.downscale(image, maxEdge: maxEdge)
    }

    // MARK: Files

    /// "Kappe <title or app> 2026-12-07 at 11.05.32.png", or "Kappe 2026-12-07 at 11.05.32.png" without a label.
    public static func fileName(label: String?, date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let cleaned = (label ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: ".")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let short = cleaned.count > 60 ? String(cleaned.prefix(60)).trimmingCharacters(in: .whitespaces) : cleaned
        return (short.isEmpty ? "Kappe " : "Kappe \(short) ") + f.string(from: date) + ".png"
    }

    /// `name` in `folder`, with " 2", " 3"… before the extension when it is taken.
    static func uniqueURL(_ name: String, in folder: URL) -> URL {
        let fm = FileManager.default
        var url = folder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Removes files in `folder` last modified more than `maxAge` before `now`. Returns how many.
    @discardableResult
    public static func cleanUp(folder: URL = folder, now: Date = Date(), maxAge: TimeInterval = maxAge) -> Int {
        TemporaryFiles.removeOld(in: folder, now: now, maxAge: maxAge)
    }

    // MARK: Preparing

    /// One copied image: its temporary file, PNG bytes and final pixel size.
    public struct Prepared: Sendable, Equatable {
        public let url: URL
        public let png: Data
        public let width: Int
        public let height: Int
        /// The Apple Intelligence description, put on the clipboard as plain text with the image ("Copy with description").
        public var aiDescription: String? = nil
    }

    /// Downscales `image`, encodes it as PNG and writes it to `folder`.
    public static func prepare(_ image: CGImage, label: String?, date: Date, maxEdge: Int = defaultMaxEdge,
                               folder: URL = folder) throws -> Prepared {
        guard let scaled = downscale(image, maxEdge: maxEdge), let data = ImageDownscale.pngData(scaled) else {
            throw Failure.encodingFailed
        }
        try Paths.ensureDirectory(folder)
        let url = uniqueURL(fileName(label: label, date: date), in: folder)
        try data.write(to: url, options: .atomic)
        return Prepared(url: url, png: data, width: scaled.width, height: scaled.height)
    }

    /// The same for an image file (a capture's library file, so its edits are included).
    public static func prepare(file: URL, label: String?, date: Date, maxEdge: Int = defaultMaxEdge,
                               folder: URL = folder) throws -> Prepared {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary) else {
            throw Failure.unreadable(file.lastPathComponent)
        }
        return try prepare(image, label: label, date: date, maxEdge: maxEdge, folder: folder)
    }

    // MARK: Clipboard

    /// PNG data plus the file URL in one item: pastes as an image into Claude, drops as a file into upload fields.
    /// With a description, the same item also carries it as plain text.
    public static func pasteboardItem(_ prepared: Prepared) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(prepared.png, forType: .png)
        item.setString(prepared.url.absoluteString, forType: .fileURL)
        if let text = prepared.aiDescription, !text.isEmpty { item.setString(text, forType: .string) }
        return item
    }

    /// Replaces the clipboard with one item per image, in the given order.
    @MainActor
    public static func write(_ prepared: [Prepared], to pasteboard: NSPasteboard = .general) {
        guard !prepared.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(prepared.map(pasteboardItem))
    }
}
