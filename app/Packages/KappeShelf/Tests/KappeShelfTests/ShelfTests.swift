// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
import Testing
import UniformTypeIdentifiers
@testable import KappeShelf

private func tempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("KappeShelfTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writePNG(width: Int, height: Int, to url: URL) throws {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(red: 1, green: 0.5, blue: 0.2, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
    #expect(CGImageDestinationFinalize(dest))
}

@Suite struct ThumbnailCacheTests {
    let tile = CGSize(width: 412, height: 257.5)

    @Test func keyIsLowercaseCaptureID() {
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        #expect(ThumbnailCache.key(for: id) == "6f9619ff-8b86-d011-b42d-00c04fc964ff.png")
        let cache = ThumbnailCache(folder: URL(fileURLWithPath: "/tmp/thumbs"), pixelSize: tile)
        #expect(cache.url(for: id).path == "/tmp/thumbs/6f9619ff-8b86-d011-b42d-00c04fc964ff.png")
    }

    @Test func defaultFolderIsInKappeCaches() {
        #expect(ThumbnailCache.defaultFolder.path.hasSuffix("Library/Caches/pro.kappe.Kappe/thumbs"))
    }

    @Test func thumbnailCoversTheTileAt2x() throws {
        let folder = try tempFolder()
        let source = folder.appendingPathComponent("shot.png")
        try writePNG(width: 2880, height: 1800, to: source)
        let cache = ThumbnailCache(folder: folder.appendingPathComponent("thumbs"), pixelSize: tile)
        let thumb = try #require(cache.thumbnail(id: UUID(), source: source))
        #expect(thumb.width >= 412 && thumb.height >= 257)
        #expect(thumb.width < 2880)
    }

    @Test func maxPixelSizeCoversBothSides() {
        // Tall capture: width decides.
        #expect(ThumbnailCache.maxPixelSize(for: CGSize(width: 1000, height: 4000), covering: tile) == 1648)
        // Small capture is never scaled up.
        #expect(ThumbnailCache.maxPixelSize(for: CGSize(width: 200, height: 100), covering: tile) == 200)
    }

    @Test func cachedUntilSourceChangesAndInvalidateRemoves() throws {
        let folder = try tempFolder()
        let source = folder.appendingPathComponent("shot.png")
        try writePNG(width: 800, height: 500, to: source)
        let cache = ThumbnailCache(folder: folder.appendingPathComponent("thumbs"), pixelSize: tile)
        let id = UUID()
        #expect(!cache.isFresh(id: id, source: source))
        _ = cache.thumbnail(id: id, source: source)
        #expect(cache.isFresh(id: id, source: source))

        // Source edited after the thumbnail was made.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: source.path)
        #expect(!cache.isFresh(id: id, source: source))
        _ = cache.thumbnail(id: id, source: source)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)],
                                              ofItemAtPath: cache.url(for: id).path)
        #expect(cache.isFresh(id: id, source: source))

        cache.invalidate(id: id)
        #expect(!FileManager.default.fileExists(atPath: cache.url(for: id).path))
        #expect(!cache.isFresh(id: id, source: source))
    }
}

@Suite struct ShelfLogicTests {
    @Test func tileFitsInsidePanel() {
        #expect(ShelfLayout.tileSize.width == ShelfLayout.width - 2 * (ShelfLayout.padding + ShelfLayout.border))
        #expect(abs(ShelfLayout.tileSize.width / ShelfLayout.tileSize.height - 208.0 / 130.0) < 1e-9)
    }

    @Test func panelGrowsThenStopsAtAvailableHeight() {
        // 16+1 padding and border each side, header 24.
        #expect(ShelfLayout.panelHeight(count: 0, captionHeight: 14, available: 800) == 58)
        // One tile: 24 + 14 + 128.75 + 6 + 14 + 34.
        #expect(ShelfLayout.panelHeight(count: 1, captionHeight: 14, available: 800) == 220.75)
        let two = ShelfLayout.panelHeight(count: 2, captionHeight: 14, available: 800)
        #expect(abs(two - (220.75 + 148.75 + 14)) < 1e-9, "got \(two)")
        #expect(ShelfLayout.panelHeight(count: 20, captionHeight: 14, available: 800) == 800)
    }

    @Test func panelSitsAtTheChosenEdge() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 872)
        #expect(ShelfLayout.panelFrame(height: 300, visibleFrame: visible, position: .right)
                == CGRect(x: 1184, y: 556, width: 240, height: 300))
        #expect(ShelfLayout.panelFrame(height: 300, visibleFrame: visible, position: .left).minX == 16)
        #expect(ShelfLayout.availableHeight(visibleFrame: visible) == 840)
    }

    @Test func fallbackTitles() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_796_641_500)   // 2026-12-07 11:05 UTC
        var c = Capture(fileName: "a.png", relativePath: "a.png", createdAt: date, width: 1, height: 1, scale: 1,
                        sourceAppName: "Sample App")
        #expect(ShelfTitle.fallback(for: c, calendar: cal) == "Sample App, 11:05")
        c.sourceAppName = nil
        #expect(ShelfTitle.fallback(for: c, calendar: cal) == "Capture 11.05")
        c.aiTitle = "Checkout flow, step 3"
        #expect(ShelfTitle.fallback(for: c, calendar: cal) == "Checkout flow, step 3")
        c.title = "Checkout"   // the user's title wins
        #expect(ShelfTitle.fallback(for: c, calendar: cal) == "Checkout")
    }

    @Test func selectionClickCommandShift() {
        let ids = (0..<5).map { _ in UUID() }
        var s = ShelfSelection()
        s.click(ids[1], modifier: .none, order: ids)
        #expect(s.selected == [ids[1]])
        s.click(ids[3], modifier: .command, order: ids)
        #expect(s.selected == [ids[1], ids[3]])
        s.click(ids[1], modifier: .command, order: ids)
        #expect(s.selected == [ids[3]])
        // Cmd-click moved the anchor to ids[1]; Shift-click extends from there.
        s.click(ids[3], modifier: .shift, order: ids)
        #expect(s.selected == Set(ids[1...3]))
        #expect(s.targets(for: ids[2], order: ids) == Array(ids[1...3]))
        #expect(s.targets(for: ids[4], order: ids) == [ids[4]])
        s.keep(only: [ids[2], ids[4]])
        #expect(s.selected == [ids[2]])
    }
}

@Suite struct SelectAllTests {
    @Test func selectsEverythingInOneStep() {
        let order = (0..<10_000).map { _ in UUID() }
        var selection = ShelfSelection()
        selection.click(order[5], modifier: .none, order: order)
        selection.selectAll(order)
        #expect(selection.selected.count == 10_000)
        #expect(selection.anchor == order.last)
        #expect(selection.targets(for: order[0], order: order).count == 10_000)
    }
}

@Suite struct ShelfKeyboardTests {
    let order = (0..<5).map { _ in UUID() }

    @Test func arrowsMoveTheSelection() {
        var selection = ShelfSelection()
        #expect(selection.move(by: 1, extend: false, order: order) == order[0])
        #expect(selection.move(by: 1, extend: false, order: order) == order[1])
        #expect(selection.selected == [order[1]])
        selection.move(by: -1, extend: false, order: order)
        selection.move(by: -1, extend: false, order: order)   // stays at the top
        #expect(selection.selected == [order[0]] && selection.cursor == order[0])
        var fromEnd = ShelfSelection()
        #expect(fromEnd.move(by: -1, extend: false, order: order) == order[4])
    }

    @Test func shiftArrowsExtendFromTheAnchor() {
        var selection = ShelfSelection()
        selection.click(order[1], modifier: .none, order: order)
        selection.move(by: 1, extend: true, order: order)
        selection.move(by: 1, extend: true, order: order)
        #expect(selection.selected == Set(order[1...3]))
        selection.move(by: -1, extend: true, order: order)
        #expect(selection.selected == Set(order[1...2]))
        #expect(selection.targets(for: order[2], order: order) == Array(order[1...2]))
    }

    @Test func keysMapToCommands() {
        typealias K = ShelfKeyCommand
        #expect(K.command(keyCode: 125, characters: nil, modifiers: []) == .move(step: 1, extend: false))
        #expect(K.command(keyCode: 126, characters: nil, modifiers: .shift) == .move(step: -1, extend: true))
        #expect(K.command(keyCode: 36, characters: "\r", modifiers: []) == .edit)
        #expect(K.command(keyCode: 51, characters: nil, modifiers: .command) == .delete)
        #expect(K.command(keyCode: 53, characters: nil, modifiers: []) == .hide)
        #expect(K.command(keyCode: 8, characters: "c", modifiers: .command) == .copy)
        #expect(K.command(keyCode: 8, characters: "C", modifiers: [.shift, .command]) == .copyForAI)
        #expect(K.command(keyCode: 0, characters: "a", modifiers: .command) == .selectAll)
        #expect(K.command(keyCode: 35, characters: "p", modifiers: []) == .pin)
        #expect(K.command(keyCode: 1, characters: "s", modifiers: []) == .star)
        #expect(K.command(keyCode: 8, characters: "c", modifiers: .option) == nil)
        #expect(K.command(keyCode: 125, characters: nil, modifiers: .command) == nil)
        #expect(K.command(keyCode: 36, characters: "\r", modifiers: .command) == nil)   // ⌘Return is not Edit
        #expect(K.command(keyCode: 51, characters: nil, modifiers: .option) == nil)
    }
}
