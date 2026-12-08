// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Foundation
@testable import KappeAI
import Testing

private func image(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func tempFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kappe-ai-\(UUID().uuidString)", isDirectory: true)
}

@Suite struct DownscaleTests {
    @Test func landscape() {
        #expect(CopyForAI.targetSize(width: 2880, height: 1800, maxEdge: 1568) == (1568, 980))
        #expect(CopyForAI.targetSize(width: 3024, height: 1964, maxEdge: 1092) == (1092, 709))
    }

    @Test func portrait() {
        #expect(CopyForAI.targetSize(width: 1170, height: 2532, maxEdge: 1568) == (725, 1568))
        #expect(CopyForAI.targetSize(width: 1800, height: 2880, maxEdge: 2048) == (1280, 2048))
    }

    @Test func alreadySmallIsNotUpscaled() {
        #expect(CopyForAI.targetSize(width: 800, height: 500, maxEdge: 1568) == (800, 500))
        #expect(CopyForAI.targetSize(width: 1, height: 1, maxEdge: 1568) == (1, 1))
    }

    @Test func exactBoundary() {
        #expect(CopyForAI.targetSize(width: 1568, height: 1000, maxEdge: 1568) == (1568, 1000))
        #expect(CopyForAI.targetSize(width: 1569, height: 1569, maxEdge: 1568) == (1568, 1568))
        #expect(CopyForAI.targetSize(width: 1000, height: 1568, maxEdge: 1568) == (1000, 1568))
        // Square and extreme ratios keep at least one pixel.
        #expect(CopyForAI.targetSize(width: 20000, height: 10, maxEdge: 1568) == (1568, 1))
    }

    @Test func downscaledImageHasTheTargetSize() throws {
        let out = try #require(CopyForAI.downscale(image(width: 2880, height: 1800), maxEdge: 1568))
        #expect(out.width == 1568 && out.height == 980)
        let small = image(width: 300, height: 200)
        #expect(CopyForAI.downscale(small, maxEdge: 1568) === small)
    }
}

@Suite struct FileTests {
    let date = ISO8601DateFormatter().date(from: "2026-12-07T11:05:32Z")!
    let utc = TimeZone(identifier: "UTC")!

    @Test func readableNames() {
        #expect(CopyForAI.fileName(label: "Checkout flow, step 3", date: date, timeZone: utc)
                == "Kappe Checkout flow, step 3 2026-12-07 at 11.05.32.png")
        #expect(CopyForAI.fileName(label: "Fennick", date: date, timeZone: utc) == "Kappe Fennick 2026-12-07 at 11.05.32.png")
        #expect(CopyForAI.fileName(label: nil, date: date, timeZone: utc) == "Kappe 2026-12-07 at 11.05.32.png")
        #expect(CopyForAI.fileName(label: "  ", date: date, timeZone: utc) == "Kappe 2026-12-07 at 11.05.32.png")
        #expect(CopyForAI.fileName(label: "a/b: c\nd", date: date, timeZone: utc) == "Kappe a-b. c d 2026-12-07 at 11.05.32.png")
        let long = CopyForAI.fileName(label: String(repeating: "x", count: 100), date: date, timeZone: utc)
        #expect(long == "Kappe \(String(repeating: "x", count: 60)) 2026-12-07 at 11.05.32.png")
    }

    @Test func sameNameTwiceGetsANumber() throws {
        let folder = tempFolder()
        let a = try CopyForAI.prepare(image(width: 10, height: 10), label: "Fennick", date: date, folder: folder)
        let b = try CopyForAI.prepare(image(width: 10, height: 10), label: "Fennick", date: date, folder: folder)
        #expect(a.url != b.url)
        #expect(b.url.lastPathComponent.hasSuffix(" 2.png"))
        #expect(a.url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
    }

    @Test func cleanupRemovesOnlyFilesOlderThan24Hours() throws {
        let folder = tempFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        let old = folder.appendingPathComponent("old.png"), recent = folder.appendingPathComponent("recent.png"),
            edge = folder.appendingPathComponent("edge.png")
        for url in [old, recent, edge] { try Data([1]).write(to: url) }
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-25 * 3600)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-23 * 3600)], ofItemAtPath: recent.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-24 * 3600 + 60)], ofItemAtPath: edge.path)
        #expect(CopyForAI.cleanUp(folder: folder, now: now) == 1)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
        #expect(FileManager.default.fileExists(atPath: edge.path))
        #expect(CopyForAI.cleanUp(folder: folder.appendingPathComponent("missing"), now: now) == 0)
        #expect(CopyForAI.folder.path.hasSuffix("Library/Caches/pro.kappe.Kappe/ai"))
    }
}

@MainActor @Suite struct PasteboardTests {
    @Test func oneItemWithPNGDataAndFileURL() throws {
        let folder = tempFolder()
        let prepared = try CopyForAI.prepare(image(width: 3000, height: 1000), label: "Brannow", date: Date(), maxEdge: 1568,
                                             folder: folder)
        #expect(prepared.width == 1568 && prepared.height == 523)
        let item = CopyForAI.pasteboardItem(prepared)
        #expect(item.types.contains(.png))
        #expect(item.types.contains(.fileURL))
        #expect(item.data(forType: .png) == prepared.png)
        #expect(item.string(forType: .fileURL).flatMap(URL.init(string:)) == prepared.url)
        // The file on disk is the same PNG.
        #expect(try Data(contentsOf: prepared.url) == prepared.png)
        let decoded = try #require(NSBitmapImageRep(data: prepared.png))
        #expect(decoded.pixelsWide == 1568 && decoded.pixelsHigh == 523)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("pro.kappe.test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let second = try CopyForAI.prepare(image(width: 100, height: 50), label: "Second", date: Date(), folder: folder)
        CopyForAI.write([prepared, second], to: pasteboard)
        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 2)
        #expect(items[0].string(forType: .fileURL) == prepared.url.absoluteString)
        #expect(items[1].string(forType: .fileURL) == second.url.absoluteString)
        #expect(items[1].data(forType: .png) == second.png)
        #expect(items[0].string(forType: .string) == nil)   // no description: no text
    }

    @Test func descriptionGoesInTheSameItem() throws {
        var prepared = try CopyForAI.prepare(image(width: 100, height: 50), label: "Brannow", date: Date(), folder: tempFolder())
        prepared.aiDescription = "A settings window with two toggles."
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("pro.kappe.test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        CopyForAI.write([prepared], to: pasteboard)
        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 1)
        #expect(items[0].data(forType: .png) == prepared.png)
        #expect(items[0].string(forType: .fileURL) == prepared.url.absoluteString)
        #expect(items[0].string(forType: .string) == "A settings window with two toggles.")
    }

    @Test func atMostTenCaptures() {
        #expect(throws: Never.self) { try CopyForAI.checkCount(10) }
        #expect(throws: CopyForAI.Failure.tooMany(11)) { try CopyForAI.checkCount(11) }
        #expect(CopyForAI.tooManyMessage == "Copy for AI works with up to 10 captures")
    }
}
