// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import KappeCore
@testable import KappeVision
import Testing
import UniformTypeIdentifiers

private func tempStore() throws -> CaptureStore {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-vision-\(UUID().uuidString).sqlite")
    return CaptureStore(database: try IndexDatabase(url: url))
}

private func capture(_ name: String, at seconds: Double) -> Capture {
    Capture(fileName: name, relativePath: name, createdAt: Date(timeIntervalSince1970: seconds), width: 10, height: 10, scale: 1)
}

/// Black text on white, drawn with AppKit.
private func image(text: String, width: Int = 900, height: Int = 200) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(.white)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    (text as NSString).draw(at: NSPoint(x: 40, y: 70), withAttributes: [.font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

private func write(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

@Suite struct TextRecognizerTests {
    @Test func readsRenderedText() throws {
        let text = try TextRecognizer.recognize(image(text: "Invoice total 148"))
        #expect(text.localizedCaseInsensitiveContains("invoice"))
        #expect(text.contains("148"))
    }

    /// Grab text copies one line per line of the image.
    @Test func keepsLineBreaks() throws {
        let lines = ["Something went wrong", "Error 500 on invoices", "Try again later"]
        let width = 1100, height = 420
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 40, y: height - 120 - i * 120),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = ctx.makeImage()!

        let found = try TextRecognizer.recognizeLines(image)
        #expect(found.count == 3)
        // Top to bottom, each box above the next.
        #expect(zip(found, found.dropFirst()).allSatisfy { $0.box.midY > $1.box.midY })
        let text = try TextRecognizer.recognize(image)
        let parts = text.components(separatedBy: "\n")
        #expect(parts.count == 3)
        #expect(parts[0].localizedCaseInsensitiveContains("went wrong"))
        #expect(parts[1].contains("500"))
        #expect(parts[2].localizedCaseInsensitiveContains("again"))
    }

    @Test func largeImagesAreScaledToTheLongEdgeLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-big-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        write(image(text: "Big", width: 6000, height: 1000), to: url)
        let loaded = try #require(TextRecognizer.loadImage(url))
        #expect(max(loaded.width, loaded.height) == TextRecognizer.maxLongEdge)
        #expect(loaded.height == 683 || loaded.height == 682)
    }

    /// A scrolling capture 12,000 px tall: read at full resolution in strips; every line once, top to bottom,
    /// boxes where the line is in the whole image, lines on a strip edge included.
    @Test func tallImagesAreReadInStrips() throws {
        let width = 1200, height = 12_000
        // Text tops in pixels from the top: every 500 px, plus two inside the overlaps of the strip edges.
        var tops = Array(stride(from: 150, to: height - 200, by: 500))
        tops += [3_960, 7_860]
        tops.sort()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let font = NSFont.systemFont(ofSize: 56)
        let labels = tops.indices.map { "Row \($0 + 10) Fennick" }
        for (top, label) in zip(tops, labels) {
            (label as NSString).draw(at: NSPoint(x: 60, y: height - top - Int(font.ascender - font.descender)),
                                     withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = ctx.makeImage()!

        let lines = try TextRecognizer.recognizeLines(image)
        #expect(lines.map(\.text) == labels)
        for (line, top) in zip(lines, tops) {
            // The box's middle is the text's middle in the whole image (within a few pixels).
            let middleFromTop = (1 - line.box.midY) * Double(height)
            #expect(abs(middleFromTop - (Double(top) + 34)) < 30, "\(line.text) at \(middleFromTop), drawn at \(top)")
            for word in line.words {
                #expect(word.box.midY > line.box.minY && word.box.midY < line.box.maxY)
            }
        }
    }

    @Test func stripsOverlapAndCoverTheImage() {
        let strips = TextRecognizer.strips(height: 12_000)
        #expect(strips.map(\.top) == [0, 3_896, 7_792, 11_688])
        #expect(strips.allSatisfy { $0.height <= 4_096 })
        #expect(strips.last?.bottom == 12_000)
        #expect(zip(strips, strips.dropFirst()).allSatisfy { $0.bottom - $1.top == 200 || $1.bottom == 12_000 })
        #expect(TextRecognizer.strips(height: 3_000) == [.init(top: 0, height: 3_000)])
    }

    /// A line in the overlap read by both strips is kept once, from the strip that saw it whole; boxes and
    /// word boxes are moved to the whole image.
    @Test func mergeKeepsAnOverlapLineOnceAndMapsBoxes() {
        // Image 8,000 rows: strips 0..<4096 and 3896..<8000 (4,104 rows; the test only needs the numbers).
        let first = TextRecognizer.Strip(top: 0, height: 4_096), second = TextRecognizer.Strip(top: 3_896, height: 4_104)
        func box(top: Double, height: Double, in strip: TextRecognizer.Strip) -> CGRect {
            let h = Double(strip.height)
            return CGRect(x: 0.1, y: 1 - (top - Double(strip.top) + height) / h, width: 0.5, height: height / h)
        }
        let word = { (b: CGRect) in [TextRecognizer.Word(start: 0, length: 4, box: CGRect(x: b.minX, y: b.minY, width: 0.1, height: b.height))] }
        let a = box(top: 1_000, height: 60, in: first)
        let cut = box(top: 4_060, height: 36, in: first) // the bottom edge cuts this one
        let whole = box(top: 4_060, height: 60, in: second)
        let b = box(top: 6_000, height: 60, in: second)
        let merged = TextRecognizer.merge([
            (first, [.init(text: "Alpha", box: a, words: word(a)), .init(text: "Bet", box: cut, words: word(cut))]),
            (second, [.init(text: "Beta", box: whole, words: word(whole)), .init(text: "Gamma", box: b, words: word(b))]),
        ], imageHeight: 8_000)
        #expect(merged.map(\.text) == ["Alpha", "Beta", "Gamma"])
        let beta = merged[1]
        #expect(abs((1 - beta.box.maxY) * 8_000 - 4_060) < 0.5)
        #expect(abs(beta.box.height * 8_000 - 60) < 0.5)
        #expect(abs(beta.words[0].box.minY - beta.box.minY) < 1e-9 && abs(beta.words[0].box.height - beta.box.height) < 1e-9)
        #expect(abs((1 - merged[2].box.maxY) * 8_000 - 6_000) < 0.5)
    }

    @Test func tallImagesLoadAtFullHeight() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-tall-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        write(image(text: "Tall", width: 1000, height: 9_000), to: url)
        let loaded = try #require(TextRecognizer.loadImage(url))
        #expect(loaded.width == 1000 && loaded.height == 9_000)
    }

    @Test func missingFileFails() {
        #expect(throws: TextRecognizer.Failure.unreadable) {
            try TextRecognizer.recognize(fileAt: URL(fileURLWithPath: "/nonexistent/x.png"))
        }
    }
}

@Suite struct TextRecognitionQueueTests {
    @Test func newestFirstDoneOrFailed() async throws {
        let store = try tempStore()
        let old = capture("old.png", at: 1), new = capture("new.png", at: 2), bad = capture("bad.png", at: 0)
        for c in [old, new, bad] { try await store.insert(c) }
        let order = Order()
        let queue = TextRecognitionQueue(store: store, folder: URL(fileURLWithPath: "/x"), enabled: true) { url in
            order.append(url.lastPathComponent)
            if url.lastPathComponent == "bad.png" { throw TextRecognizer.Failure.unreadable }
            return "text of \(url.lastPathComponent)"
        }
        await queue.start()
        await queue.idle()
        #expect(order.items == ["new.png", "old.png", "bad.png"])
        #expect(try await store.text(for: new.id) == "text of new.png")
        #expect(try await store.capture(id: bad.id)?.textStatus == .failed)
        #expect(try await store.nextPendingText() == nil)   // no retry loop
    }

    @Test func offMeansNothingRuns() async throws {
        let store = try tempStore()
        try await store.insert(capture("a.png", at: 1))
        let order = Order()
        let queue = TextRecognitionQueue(store: store, folder: URL(fileURLWithPath: "/x"), enabled: false) { url in
            order.append(url.lastPathComponent)
            return ""
        }
        await queue.start()
        await queue.kick()
        await queue.idle()
        #expect(order.items.isEmpty)
        await queue.setEnabled(true)
        await queue.idle()
        #expect(order.items == ["a.png"])
    }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func append(_ s: String) { lock.withLock { list.append(s) } }
    var items: [String] { lock.withLock { list } }
}
