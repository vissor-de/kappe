// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import UniformTypeIdentifiers

/// Shelf thumbnails on disk, one PNG per capture id. A thumbnail is reused while it is newer
/// than its source file; a changed source (edited later) makes a new one.
public struct ThumbnailCache: Sendable {
    public let folder: URL
    /// Pixel size the thumbnail must cover (the tile at 2x).
    public let pixelSize: CGSize

    /// ~/Library/Caches/pro.kappe.Kappe/thumbs
    public static var defaultFolder: URL {
        Paths.caches.appendingPathComponent("thumbs", isDirectory: true)
    }

    /// One cache for the Shelf, the menu panel and the Library: big enough for the largest of them,
    /// the Library's detail preview (280 × 175 pt) and widest grid tile (320 × 133 pt), at 2x.
    public static let shared = ThumbnailCache(pixelSize: CGSize(width: 640, height: 350))

    public init(folder: URL = ThumbnailCache.defaultFolder, pixelSize: CGSize) {
        self.folder = folder
        self.pixelSize = pixelSize
    }

    /// Cache file name for a capture: its id in lowercase, as stored in the index.
    public static func key(for id: UUID) -> String { "\(id.uuidString.lowercased()).png" }

    public func url(for id: UUID) -> URL { folder.appendingPathComponent(Self.key(for: id)) }

    /// True if a cached thumbnail exists and is not older than `source`.
    public func isFresh(id: UUID, source: URL) -> Bool {
        let fm = FileManager.default
        guard let thumb = try? fm.attributesOfItem(atPath: url(for: id).path)[.modificationDate] as? Date else { return false }
        guard let original = try? fm.attributesOfItem(atPath: source.path)[.modificationDate] as? Date else { return true }
        return thumb >= original
    }

    /// The thumbnail, from the cache or made now. Call off the main thread.
    public func thumbnail(id: UUID, source: URL) -> CGImage? {
        if isFresh(id: id, source: source), let cached = Self.load(url(for: id)), covers(cached, source: source) { return cached }
        guard let image = Self.make(from: source, covering: pixelSize) else { return nil }
        write(image, to: url(for: id))
        return image
    }

    /// The thumbnail decoded at the size it is drawn: ImageIO reads the cached file (made first when it is
    /// missing or stale) and decodes just the pixels that cover `target`, at once. A tile then draws it
    /// as it is, without scaling a bigger image or decoding it on the main thread. Call off the main thread.
    public func thumbnail(id: UUID, source: URL, covering target: CGSize) -> CGImage? {
        let file = url(for: id)
        if !(isFresh(id: id, source: source) && fileCovers(file, source: source)) {
            guard let made = Self.make(from: source, covering: pixelSize) else { return nil }
            write(made, to: file)
            guard FileManager.default.fileExists(atPath: file.path) else { return made }
        }
        return Self.make(from: file, covering: target)
    }

    /// `covers(_:source:)` for the cached file, read from its header without decoding it.
    func fileCovers(_ file: URL, source: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        return covers(longestSide: max(w, h), source: source)
    }

    /// A thumbnail made for a smaller tile is made again at this cache's size.
    func covers(_ cached: CGImage, source: URL) -> Bool {
        covers(longestSide: max(cached.width, cached.height), source: source)
    }

    private func covers(longestSide: Int, source: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return true }
        return longestSide >= Self.maxPixelSize(for: CGSize(width: w, height: h), covering: pixelSize)
    }

    public func invalidate(id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    /// Longest side the thumbnail needs so that it still covers `target` when filled.
    public static func maxPixelSize(for imageSize: CGSize, covering target: CGSize) -> Int {
        guard imageSize.width > 0, imageSize.height > 0 else { return Int(max(target.width, target.height)) }
        let factor = min(1, max(target.width / imageSize.width, target.height / imageSize.height))
        return Int((max(imageSize.width, imageSize.height) * factor).rounded(.up))
    }

    static func make(from source: URL, covering target: CGSize) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize(for: CGSize(width: w, height: h), covering: target),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Decoded here, off the main thread; a lazily decoded image would be decoded when a tile first
        // draws, on the main thread, while scrolling.
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func write(_ image: CGImage, to url: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
