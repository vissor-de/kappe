// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import UniformTypeIdentifiers

/// The app that was in front when the capture started.
public struct SourceApp: Sendable, Equatable {
    public let name: String?
    public let bundleID: String?

    public init(name: String?, bundleID: String?) {
        self.name = name
        self.bundleID = bundleID
    }
}

/// Result of saving one capture.
public struct SavedCapture: Sendable {
    public let capture: Capture
    public let fileURL: URL
    /// PNG data of the image, for the clipboard (same bytes as the file when the format is PNG).
    public let pngData: Data
}

public enum ImageEncoder {
    /// JPEG quality when the Library is set to JPEG.
    public static let jpegQuality = 0.9

    /// Encodes with DPI metadata (72 x scale), so a 2x capture displays at its point size.
    public static func data(for image: CGImage, format: ImageFormat, scale: Double) throws -> Data {
        let type = (format == .png ? UTType.png : UTType.jpeg).identifier as CFString
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else {
            throw CaptureError.failed("Could not create the image encoder")
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.failed("Could not encode the image")
        }
        return data as Data
    }
}

/// Why a capture was not fully saved, with what was made so far so the caller can still hand it over.
public enum CaptureSaveError: Error {
    /// The file could not be written (folder unplugged, disk full, read-only): the encoded PNG is all there is.
    case notWritten(png: Data, underlying: Error)
    /// The file is on disk but the index did not take the row; the folder sync imports it later.
    case notIndexed(SavedCapture, underlying: Error)

    public var underlying: Error {
        switch self {
        case let .notWritten(_, error), let .notIndexed(_, error): error
        }
    }
}

/// Writes a cropped capture to the library folder and the index.
public struct CaptureSaver: Sendable {
    public let fileStore: FileStore
    public let captureStore: CaptureStore?

    public init(fileStore: FileStore, captureStore: CaptureStore?) {
        self.fileStore = fileStore
        self.captureStore = captureStore
    }

    /// Encodes, writes the file (year/month folder, collision-safe name), inserts the `captures` row.
    /// The file is kept even if the index insert fails; the index can be rebuilt from the folder.
    /// `onShelf` is the "Show on Shelf" setting at capture time.
    /// `title`: the capture's own title (Save as capture in the editor's cut out), none for a fresh capture.
    public func save(_ frame: FrozenImage, scale: Double, format: ImageFormat,
                     source: SourceApp?, capturedAt date: Date, onShelf: Bool = true, title: String? = nil) async throws -> SavedCapture {
        let image = frame.image
        let png = try ImageEncoder.data(for: image, format: .png, scale: scale)
        let fileData = format == .png ? png : try ImageEncoder.data(for: image, format: format, scale: scale)
        let relativePath: String
        do {
            relativePath = try fileStore.write(fileData, fileExtension: format.fileExtension, capturedAt: date)
        } catch {
            throw CaptureSaveError.notWritten(png: png, underlying: error)
        }

        var capture = Capture(
            fileName: (relativePath as NSString).lastPathComponent,
            relativePath: relativePath,
            createdAt: date,
            width: image.width,
            height: image.height,
            scale: scale,
            sourceAppName: source?.name,
            sourceBundleId: source?.bundleID,
            onShelf: onShelf
        )
        capture.title = title
        let saved = SavedCapture(capture: capture, fileURL: fileStore.folder.appendingPathComponent(relativePath), pngData: png)
        do {
            try await captureStore?.insert(capture)
        } catch {
            throw CaptureSaveError.notIndexed(saved, underlying: error)
        }
        return saved
    }
}

/// A CGImage that can cross into the saver's async work. CGImage is immutable.
public struct FrozenImage: @unchecked Sendable {
    public let image: CGImage
    public init(_ image: CGImage) { self.image = image }
}
