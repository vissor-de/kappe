// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import Testing
@testable import KappeCapture

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("KappeCaptureTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func solidImage(width: Int, height: Int) throws -> CGImage {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(red: 0.95, green: 0.76, blue: 0.87, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(ctx.makeImage())
}

@Suite struct CaptureSaverTests {
    let date = Date(timeIntervalSince1970: 1_796_641_532)   // 2026-12-07 11:05:32 UTC
    let utc = TimeZone(identifier: "UTC")!

    @Test func writesFileAndCaptureRow() async throws {
        let folder = try tempFolder()
        let db = try IndexDatabase(url: folder.appendingPathComponent("index.sqlite"))
        let store = CaptureStore(database: db)
        let saver = CaptureSaver(fileStore: FileStore(folder: folder, timeZone: utc), captureStore: store)

        let saved = try await saver.save(FrozenImage(try solidImage(width: 1120, height: 680)), scale: 2, format: .png,
                                         source: SourceApp(name: "Sample App", bundleID: "com.example.sample"),
                                         capturedAt: date)

        let row = try #require(try await store.capture(id: saved.capture.id))
        #expect(row.width == 1120)
        #expect(row.height == 680)
        #expect(row.scale == 2)
        #expect(row.createdAt == date)
        #expect(row.sourceAppName == "Sample App")
        #expect(row.sourceBundleId == "com.example.sample")
        #expect(row.relativePath == "2026/12/\(row.fileName)")
        #expect(row.fileName.hasSuffix(".png"))
        #expect(row.onShelf)
        #expect(!row.starred)
        #expect(row.textStatus == .pending)

        let source = try #require(CGImageSourceCreateWithURL(saved.fileURL as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.png")
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 1120)
        #expect(props[kCGImagePropertyDPIWidth] as? Double == 144)
        #expect(saved.pngData == (try Data(contentsOf: saved.fileURL)))
    }

    @Test func jpegSettingWritesJpg() async throws {
        let folder = try tempFolder()
        let saver = CaptureSaver(fileStore: FileStore(folder: folder, timeZone: utc), captureStore: nil)
        let saved = try await saver.save(FrozenImage(try solidImage(width: 40, height: 30)), scale: 1, format: .jpeg,
                                         source: nil, capturedAt: date)
        #expect(saved.capture.fileName.hasSuffix(".jpg"))
        #expect(saved.capture.sourceAppName == nil)
        let source = try #require(CGImageSourceCreateWithURL(saved.fileURL as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
        // Clipboard data is PNG regardless of the file format.
        let clip = try #require(CGImageSourceCreateWithData(saved.pngData as CFData, nil))
        #expect(CGImageSourceGetType(clip) as String? == "public.png")
    }

    @Test func secondCaptureInSameSecondGetsSuffix() async throws {
        let folder = try tempFolder()
        let saver = CaptureSaver(fileStore: FileStore(folder: folder, timeZone: utc), captureStore: nil)
        let image = FrozenImage(try solidImage(width: 10, height: 10))
        let a = try await saver.save(image, scale: 1, format: .png, source: nil, capturedAt: date)
        let b = try await saver.save(image, scale: 1, format: .png, source: nil, capturedAt: date)
        #expect(a.capture.fileName != b.capture.fileName)
        #expect(b.capture.fileName.hasSuffix(" 2.png"))
    }
}

/// 1.0 audit: a capture whose file cannot be written still hands back its pixels.
@Suite struct CaptureSaveFailureTests {
    @Test func unwritableFolderReturnsThePNG() async throws {
        let base = try tempFolder()
        let blocked = base.appendingPathComponent("not a folder")
        try Data("x".utf8).write(to: blocked)   // a file where the save folder should be: nothing can be written
        let saver = CaptureSaver(fileStore: FileStore(folder: blocked), captureStore: nil)
        do {
            _ = try await saver.save(FrozenImage(try solidImage(width: 40, height: 30)), scale: 1, format: .png,
                                     source: nil, capturedAt: Date())
            Issue.record("saving into a file should fail")
        } catch let CaptureSaveError.notWritten(png, _) {
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(props[kCGImagePropertyPixelWidth] as? Int == 40)
        }
    }

    @Test func indexFailureKeepsTheFile() async throws {
        let folder = try tempFolder()
        let db = try IndexDatabase(url: folder.appendingPathComponent("index.sqlite"))
        try await db.writer.write { db in try db.execute(sql: "DROP TABLE captures") }   // the insert fails
        let saver = CaptureSaver(fileStore: FileStore(folder: folder), captureStore: CaptureStore(database: db))
        do {
            _ = try await saver.save(FrozenImage(try solidImage(width: 40, height: 30)), scale: 1, format: .png,
                                     source: nil, capturedAt: Date())
            Issue.record("the insert should fail")
        } catch let CaptureSaveError.notIndexed(saved, _) {
            #expect(FileManager.default.fileExists(atPath: saved.fileURL.path))
        }
    }
}
