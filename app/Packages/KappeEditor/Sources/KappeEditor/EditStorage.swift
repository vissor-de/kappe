// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import UniformTypeIdentifiers

/// Non-destructive editing on disk (docs/02-architecture.md, Originals and edits):
/// - the untouched original: Application Support/Kappe/originals/<id>.<ext>, copied on the first save;
/// - the annotations: Application Support/Kappe/edits/<id>.json;
/// - the library file: always the rendered result, at the original's full pixel size.
///
/// Kappe never overwrites a change made elsewhere: the annotations JSON records the size and modification
/// date of Kappe's last render ("renderedFile"). When the library file no longer matches it (another app
/// edited it), the current file becomes the new original: the old original and the JSON go to the Trash and
/// editing starts fresh (`load` and `save` both check).
public struct EditStorage: Sendable {
    public let originals: URL
    public let edits: URL
    private let trash: any Trash

    public static let `default` = EditStorage(base: Paths.applicationSupport)

    public init(base: URL, trash: any Trash = SystemTrash()) {
        originals = base.appendingPathComponent("originals", isDirectory: true)
        edits = base.appendingPathComponent("edits", isDirectory: true)
        self.trash = trash
    }

    public static let jpegQuality = 0.9   // as KappeCapture's CaptureSaver

    public func editsURL(id: UUID) -> URL {
        edits.appendingPathComponent(Capture.key(id) + ".json")
    }

    /// The saved original, whatever its extension.
    public func originalURL(id: UUID) -> URL? {
        let fm = FileManager.default
        for ext in ["png", "jpg", "jpeg", "heic"] {
            let url = originals.appendingPathComponent(Capture.key(id) + "." + ext)
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    public func hasEdits(id: UUID) -> Bool { originalURL(id: id) != nil }

    // MARK: Load

    public struct Session: @unchecked Sendable {
        public let original: CGImage
        public var document: EditDocument
        /// The library file had changed in another app: its edits went to the Trash and this is a fresh start.
        public var startedFresh = false
    }

    public enum StorageError: Error, Equatable {
        case unreadableImage(URL)
        case encodingFailed
        /// Saving found the library file changed in another app. Nothing was written; the old original and
        /// edits are in the Trash and the current file is the new original.
        case changedElsewhere
    }

    /// The original (saved, or the library file itself when never edited) and its annotations.
    /// A library file changed in another app since Kappe's last render starts fresh (`startedFresh`).
    public func load(id: UUID, file: URL, scale: Double) throws -> Session {
        let startedFresh = try startFreshIfChangedElsewhere(id: id, file: file)
        var session = try loadStored(id: id, file: file, scale: scale)
        session.startedFresh = startedFresh
        return session
    }

    private func loadStored(id: UUID, file: URL, scale: Double) throws -> Session {
        let source = originalURL(id: id) ?? file
        guard let image = Self.loadImage(source) else { throw StorageError.unreadableImage(source) }
        let pointScale = scale > 0 ? scale : 1
        let fresh = EditDocument(imageWidth: Double(image.width) / pointScale, imageHeight: Double(image.height) / pointScale,
                                 scale: pointScale)
        guard let data = try? Data(contentsOf: editsURL(id: id)) else {
            return Session(original: image, document: fresh)
        }
        var document = try EditDocument.decode(data)
        // Without a saved original the image was never edited: only the dismissed suggestions count.
        guard originalURL(id: id) != nil else {
            var unedited = fresh
            unedited.dismissedRedactions = document.dismissedRedactions
            return Session(original: image, document: unedited)
        }
        // The original decides the size; a document from elsewhere is fitted to it.
        if Int((document.imageWidth * document.scale).rounded()) != image.width {
            document.imageWidth = fresh.imageWidth
            document.imageHeight = fresh.imageHeight
            document.scale = fresh.scale
        }
        return Session(original: image, document: document)
    }

    // MARK: Save

    public struct Saved: Sendable, Equatable {
        public let size: Int64
        public let modified: Double
        public let pixelWidth: Int
        public let pixelHeight: Int
    }

    /// Writes the rendered image over the library file (its star and note attributes kept), keeping the
    /// original and the JSON. A document with nothing in it (no objects, crop or presentation) reverts instead,
    /// keeping a JSON with only the dismissed redaction suggestions when there are some.
    /// `wallpaper` is the desktop picture for the Wallpaper background.
    /// Throws `changedElsewhere` (writing nothing) when the library file changed in another app since
    /// Kappe's last render.
    @discardableResult
    public func save(_ document: EditDocument, id: UUID, file: URL, original: CGImage, wallpaper: CGImage? = nil) throws -> Saved {
        if try startFreshIfChangedElsewhere(id: id, file: file) { throw StorageError.changedElsewhere }
        guard !document.isUnedited else {
            let saved = try revert(id: id, file: file)
            if !document.dismissedRedactions.isEmpty {
                try Paths.ensureDirectory(edits)
                let kept = EditDocument(imageWidth: document.imageWidth, imageHeight: document.imageHeight, scale: document.scale,
                                        dismissedRedactions: document.dismissedRedactions)
                try kept.encoded().write(to: editsURL(id: id), options: .atomic)
            }
            return saved
        }
        let fm = FileManager.default
        try Paths.ensureDirectory(originals)
        try Paths.ensureDirectory(edits)
        if originalURL(id: id) == nil {
            let ext = file.pathExtension.isEmpty ? "png" : file.pathExtension.lowercased()
            try fm.copyItem(at: file, to: originals.appendingPathComponent(Capture.key(id) + "." + ext))
        }
        let type = Self.type(for: file)
        guard let rendered = EditRenderer.render(Self.forOutput(document, type: type), original: original, wallpaper: wallpaper)
        else { throw StorageError.encodingFailed }
        let data = try Self.encode(rendered, as: type, scale: document.scale)
        try replace(file, with: data)
        try Self.encoded(document, rendered: FileStamp(file)).write(to: editsURL(id: id), options: .atomic)
        return try Self.stats(file)
    }

    /// Puts the original back as the library file and forgets the edits. Throws `changedElsewhere` (writing
    /// nothing) when the library file changed in another app since Kappe's last render.
    @discardableResult
    public func revert(id: UUID, file: URL) throws -> Saved {
        if try startFreshIfChangedElsewhere(id: id, file: file) { throw StorageError.changedElsewhere }
        let fm = FileManager.default
        if let original = originalURL(id: id) {
            try replace(file, with: try Data(contentsOf: original))
            try fm.removeItem(at: original)
        }
        try? fm.removeItem(at: editsURL(id: id))
        return try Self.stats(file)
    }

    // MARK: Changes made elsewhere

    /// Size and modification date of a file, read from the file system each time.
    public struct FileStamp: Codable, Equatable, Sendable {
        public var size: Int64
        public var modified: Double

        public init(size: Int64, modified: Double) {
            self.size = size
            self.modified = modified
        }

        public init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attributes[.size] as? NSNumber)?.int64Value,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.init(size: size, modified: modified.timeIntervalSince1970)
        }

        func matches(_ other: FileStamp) -> Bool { size == other.size && abs(modified - other.modified) < 0.001 }
    }

    /// The size and date of Kappe's last render of this capture, from the annotations JSON. nil when there is
    /// none (never edited, or edited by a Kappe from before this was recorded).
    public func renderedStamp(id: UUID) -> FileStamp? {
        guard let data = try? Data(contentsOf: editsURL(id: id)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stamp = object[Self.renderedKey] as? [String: Any],
              let size = (stamp["size"] as? NSNumber)?.int64Value,
              let modified = (stamp["modified"] as? NSNumber)?.doubleValue else { return nil }
        return FileStamp(size: size, modified: modified)
    }

    /// True when the capture has an original and the library file is not Kappe's last render of it.
    /// A missing library file is not a change: there is nothing to keep.
    public func changedElsewhere(id: UUID, file: URL) -> Bool {
        guard originalURL(id: id) != nil, let rendered = renderedStamp(id: id), let current = FileStamp(file) else { return false }
        return !current.matches(rendered)
    }

    /// When the library file changed in another app: the old original and the annotations go to the Trash,
    /// so the current file is the original from now on. True when that happened.
    func startFreshIfChangedElsewhere(id: UUID, file: URL) throws -> Bool {
        guard changedElsewhere(id: id, file: file) else { return false }
        if let original = originalURL(id: id) { try trash.trash(original) }
        let json = editsURL(id: id)
        if FileManager.default.fileExists(atPath: json.path) { try trash.trash(json) }
        return true
    }

    static let renderedKey = "renderedFile"

    /// The document's JSON with the stamp of the render it produced.
    static func encoded(_ document: EditDocument, rendered: FileStamp?) throws -> Data {
        let data = try document.encoded()
        guard let rendered, var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        object[renderedKey] = ["size": rendered.size, "modified": rendered.modified]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    /// Atomic replace of the file's bytes; extended attributes (star, note) are carried over.
    private func replace(_ file: URL, with data: Data) throws {
        let attributes = CaptureAttributes.read(from: file)
        try data.write(to: file, options: .atomic)
        CaptureAttributes.write(attributes, to: file)
    }

    public static func stats(_ file: URL) throws -> Saved {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var w = 0, h = 0
        if let src = CGImageSourceCreateWithURL(file as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        return Saved(size: Int64(values.fileSize ?? 0), modified: (values.contentModificationDate ?? Date()).timeIntervalSince1970,
                     pixelWidth: w, pixelHeight: h)
    }

    // MARK: Images

    public static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: true] as CFDictionary)
    }

    /// JPEG has no transparency: padding without a background, or a lifted subject on background None,
    /// would turn black, so it gets Light. PNG keeps them transparent.
    public static func forOutput(_ document: EditDocument, type: UTType) -> EditDocument {
        guard type != .png, document.presentation.padding > 0 || document.lift?.background == .colour(nil),
              document.presentation.background == .none else { return document }
        var doc = document
        doc.presentation.background = .light
        return doc
    }

    public static func type(for file: URL) -> UTType {
        switch file.pathExtension.lowercased() {
        case "jpg", "jpeg": .jpeg
        case "heic": .heic
        default: .png
        }
    }

    /// PNG or JPEG (or HEIC) with DPI 72 × scale, so a 2x image shows at its point size.
    public static func encode(_ image: CGImage, as type: UTType, scale: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw StorageError.encodingFailed
        }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
        if type != .png { properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw StorageError.encodingFailed }
        return data as Data
    }
}
