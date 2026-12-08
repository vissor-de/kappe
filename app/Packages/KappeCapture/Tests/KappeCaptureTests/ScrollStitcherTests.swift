// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeCapture
import Testing

/// A synthetic page: text-like lines (dark bars of varying width on white), coloured blocks with a
/// vertical gradient, blank gaps, and optionally a section of a repeated stripe pattern. Pixels are
/// RGBA, rows top to bottom.
private struct Page {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int = 240, height: Int = 2400, seed: UInt64 = 7, pattern: Range<Int>? = nil) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 255, count: width * height * 4)
        var rng = seed
        func next() -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % 1_000_000)
        }
        var y = 8
        while y < height {
            if let pattern, pattern.contains(y) {
                // Stripes repeating every 24 rows: any whole multiple of 24 fits inside this section.
                for row in y..<min(pattern.upperBound, height) {
                    let phase = (row - pattern.lowerBound) % 24
                    if phase < 8 { fill(row, 20, width - 40, (40, 40, 40)) } else if phase < 12 { fill(row, 20, 60, (200, 60, 60)) }
                }
                y = pattern.upperBound + 6
                continue
            }
            if next() % 7 == 0 {
                // A coloured block with a gradient: every row differs.
                let h = 40 + next() % 80, x = 10 + next() % 40, w = 80 + next() % (width - 120)
                let base = (next() % 200, next() % 200, next() % 200)
                for row in y..<min(y + h, height) {
                    let t = (row - y) * 50 / h
                    fill(row, x, w, (base.0 + t, base.1 + t / 2, base.2))
                }
                y += h + 12
            } else {
                // A line of text: words as bars.
                let h = 8 + next() % 6
                var x = 12
                while x < width - 30 {
                    let w = 8 + next() % 40
                    let shade = 20 + next() % 60
                    for row in y..<min(y + h, height) { fill(row, x, min(w, width - 20 - x), (shade, shade, shade + 10)) }
                    x += w + 5 + next() % 6
                }
                y += h + 6 + next() % 8
            }
        }
    }

    mutating func fill(_ row: Int, _ x: Int, _ w: Int, _ c: (Int, Int, Int)) {
        guard w > 0 else { return }
        for col in x..<min(x + w, width) {
            let i = (row * width + col) * 4
            pixels[i] = UInt8(clamping: c.0); pixels[i + 1] = UInt8(clamping: c.1); pixels[i + 2] = UInt8(clamping: c.2); pixels[i + 3] = 255
        }
    }

    func rows(_ range: Range<Int>) -> [UInt8] { Array(pixels[(range.lowerBound * width * 4)..<(range.upperBound * width * 4)]) }
}

/// A sticky band: a solid colour with a few marks, the same in every frame.
private func band(width: Int, height: Int, colour: (UInt8, UInt8, UInt8)) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let mark = (x / 16 + y / 6) % 5 == 0
            out[i] = mark ? 250 : colour.0; out[i + 1] = mark ? 250 : colour.1; out[i + 2] = mark ? 250 : colour.2; out[i + 3] = 255
        }
    }
    return out
}

private struct Viewport {
    let height: Int
    var header = 0
    var footer = 0

    /// What the region shows with the page scrolled to `y`: the header, page rows `y + header ..< y + height - footer`
    /// (the page under the header is hidden), the footer.
    func frame(_ page: Page, at y: Int) -> CGImage {
        var bytes: [UInt8] = []
        if header > 0 { bytes += band(width: page.width, height: header, colour: (30, 60, 120)) }
        bytes += page.rows((y + header)..<(y + height - footer))
        if footer > 0 { bytes += band(width: page.width, height: footer, colour: (230, 230, 220)) }
        return ScrollStitcher.image(bytes, width: page.width, height: height, like: blank)!
    }

    /// The expected result after scrolling to `last`: the header once, the page, the footer once.
    func expected(_ page: Page, last: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        if header > 0 { bytes += band(width: page.width, height: header, colour: (30, 60, 120)) }
        bytes += page.rows(header..<(last + height - footer))
        if footer > 0 { bytes += band(width: page.width, height: footer, colour: (230, 230, 220)) }
        return bytes
    }
}

private let blank: CGImage = {
    let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}()

private func bytes(_ image: CGImage) -> [UInt8] {
    let w = image.width, h = image.height
    var out = [UInt8](repeating: 0, count: w * h * 4)
    out.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return out
}

/// Largest per-channel difference, and the first differing row (for failure messages).
private func compare(_ a: [UInt8], _ b: [UInt8], width: Int) -> (max: Int, row: Int?) {
    guard a.count == b.count else { return (255, nil) }
    var worst = 0
    var first: Int?
    for i in 0..<a.count {
        let d = abs(Int(a[i]) - Int(b[i]))
        if d > worst { worst = d }
        if d > 1, first == nil { first = i / (width * 4) }
    }
    return (worst, first)
}

/// Stitches the frames at `positions`; checks height and pixels against the page.
private func run(_ page: Page, _ viewport: Viewport, _ positions: [Int], sourceComment: Comment = "") throws -> ScrollStitcher {
    let stitcher = ScrollStitcher()
    for y in positions {
        let r = stitcher.add(viewport.frame(page, at: y))
        if ProcessInfo.processInfo.environment["STITCH_DEBUG"] != nil { print("STITCH \(y): \(r)") }
    }
    let result = try #require(stitcher.result())
    let deepest = positions.max()!
    #expect(result.height == deepest + viewport.height, sourceComment)
    #expect(result.width == page.width)
    let diff = compare(bytes(result), viewport.expected(page, last: deepest), width: page.width)
    #expect(diff.max <= 1, "first differing row \(String(describing: diff.row)) \(sourceComment)")
    return stitcher
}

@Suite struct ScrollStitcherTests {
    @Test func smallOffsets() throws {
        let page = Page()
        let positions = Array(stride(from: 0, through: 600, by: 7))
        let s = try run(page, Viewport(height: 300), positions)
        #expect(s.acceptedFrames == positions.count)
    }

    @Test func singlePixelSteps() throws {
        _ = try run(Page(), Viewport(height: 300), Array(0...40))
    }

    @Test func largeOffsets() throws {
        // 300-row frames moved by up to 250 rows: 50 rows of overlap.
        _ = try run(Page(), Viewport(height: 300), [0, 230, 480, 730, 960, 1210, 1460])
    }

    @Test func mixedOffsets() throws {
        _ = try run(Page(seed: 99), Viewport(height: 320), [0, 3, 50, 190, 191, 400, 437, 640, 900, 1100, 1105])
    }

    @Test func stickyHeaderAndFooter() throws {
        let viewport = Viewport(height: 300, header: 40, footer: 30)
        let s = try run(Page(), viewport, [0, 12, 90, 200, 330, 470, 640, 660])
        #expect(s.stickyTop >= 40 && s.stickyBottom >= 30)
    }

    @Test func stickyHeaderOnly() throws {
        let s = try run(Page(seed: 3), Viewport(height: 280, header: 52), [0, 20, 140, 260, 300, 410])
        #expect(s.stickyTop >= 52)
    }

    @Test func stickyFooterOnly() throws {
        let s = try run(Page(seed: 4), Viewport(height: 280, footer: 44), [0, 5, 100, 210, 330, 350])
        #expect(s.stickyBottom >= 44)
    }

    @Test func stickyBandsWithLargeOffsets() throws {
        // 300 rows, 70 of them sticky: the 230 that scroll move by up to 170.
        _ = try run(Page(seed: 11), Viewport(height: 300, header: 40, footer: 30), [0, 170, 340, 500, 670])
    }

    @Test func repeatedPatternDoesNotFoolMatching() throws {
        // A 24-row stripe section from 400 to 600; moves of 24 and 48 rows inside it would fit as well as 0.
        let page = Page(seed: 21, pattern: 400..<600)
        _ = try run(page, Viewport(height: 300), [0, 100, 200, 224, 248, 272, 296, 320, 344, 368, 392, 500, 548])
        _ = try run(page, Viewport(height: 300, header: 36, footer: 0), [0, 140, 264, 288, 312, 336, 460])
    }

    @Test func framesWithoutChangeAreSkipped() throws {
        let page = Page()
        let viewport = Viewport(height: 300)
        let stitcher = ScrollStitcher()
        #expect(stitcher.add(viewport.frame(page, at: 0)) == .first)
        #expect(stitcher.add(viewport.frame(page, at: 0)) == .unchanged)
        #expect(stitcher.add(viewport.frame(page, at: 60)) == .accepted(offset: 60, added: 60))
        #expect(stitcher.add(viewport.frame(page, at: 60)) == .unchanged)
        #expect(stitcher.add(viewport.frame(page, at: 60)) == .unchanged)
        #expect(stitcher.add(viewport.frame(page, at: 130)) == .accepted(offset: 70, added: 70))
        #expect(stitcher.height == 430)
        #expect(compare(bytes(try #require(stitcher.result())), viewport.expected(page, last: 130), width: page.width).max <= 1)
        // Duplicates inside a run give the same result as without them.
        _ = try run(page, viewport, [0, 0, 10, 10, 10, 80, 80, 150])
    }

    @Test func scrollingBackUpAddsNothing() throws {
        let page = Page(seed: 5)
        _ = try run(page, Viewport(height: 300, header: 30, footer: 20), [0, 100, 200, 150, 90, 160, 260, 400])
    }

    @Test func aFrameThatDoesNotFitIsRejectedAndTheNextOneStillMatches() throws {
        let page = Page()
        let viewport = Viewport(height: 300)
        let stitcher = ScrollStitcher()
        stitcher.add(viewport.frame(page, at: 0))
        stitcher.add(viewport.frame(page, at: 80))
        // A different page entirely (a window switched in front).
        #expect(stitcher.add(viewport.frame(Page(seed: 1234), at: 700)) == .rejected)
        // Moved further than one frame: no overlap with the reference.
        #expect(stitcher.add(viewport.frame(page, at: 500)) == .rejected)
        #expect(stitcher.add(viewport.frame(page, at: 200)) == .accepted(offset: 120, added: 120))
        #expect(stitcher.height == 500)
        #expect(compare(bytes(try #require(stitcher.result())), viewport.expected(page, last: 200), width: page.width).max <= 1)
        // Another size.
        let small = ScrollStitcher.image(page.rows(0..<100), width: page.width, height: 100, like: blank)!
        #expect(stitcher.add(small) == .rejected)
    }

    @Test func stopsAtTheHeightLimit() throws {
        let page = Page(height: 2400)
        let viewport = Viewport(height: 300)
        let stitcher = ScrollStitcher(maxHeight: 1000)
        stitcher.add(viewport.frame(page, at: 0))
        #expect(stitcher.add(viewport.frame(page, at: 400)) == .rejected)   // no overlap
        stitcher.add(viewport.frame(page, at: 200))
        stitcher.add(viewport.frame(page, at: 400))
        stitcher.add(viewport.frame(page, at: 600))
        #expect(stitcher.add(viewport.frame(page, at: 750)) == .limitReached)
        #expect(stitcher.reachedLimit)
        #expect(stitcher.add(viewport.frame(page, at: 650)) == .limitReached)
        let result = try #require(stitcher.result())
        #expect(result.height == 900)
        #expect(compare(bytes(result), viewport.expected(page, last: 600), width: page.width).max <= 1)
        #expect(ScrollStitcher.maxHeight == 20_000)
    }

    @Test func seamsMarkWhereFramesJoin() throws {
        let s = try run(Page(), Viewport(height: 300), [0, 100, 250])
        #expect(s.seams == [0, 300, 400])
    }

    @Test func aLongPageAtRetinaWidth() throws {
        // 1000 × 700 frames, 40 moves of 90 to 160 rows: a 6,000-row result.
        let page = Page(width: 1000, height: 6200, seed: 42)
        var positions = [0]
        var y = 0
        var step = 90
        while y + step + 700 <= 6000 {
            y += step
            positions.append(y)
            step = 90 + (step * 7) % 71
        }
        _ = try run(page, Viewport(height: 700, header: 60, footer: 0), positions)
    }

    @Test func topRowsMatchTheResult() throws {
        let viewport = Viewport(height: 300, header: 30, footer: 20)
        let s = try run(Page(), viewport, [0, 120, 260, 400])
        let full = bytes(try #require(s.result()))
        let rowBytes = 240 * 4
        for rows in [1, 150, 300, 500, 700] {   // inside the canvas, across its end, and past the result
            let top = try #require(s.top(rows: rows))
            let n = min(rows, s.height)
            #expect(top.height == n)
            #expect(compare(bytes(top), Array(full[0..<(n * rowBytes)]), width: 240).max == 0)
        }
    }

    @Test func engineSkipsIdenticalFramesAndUpdatesThePreview() async throws {
        let page = Page()
        let viewport = Viewport(height: 300)
        // Preview box 120 × 300 px: it shows the top 600 rows of a 240 px wide result.
        let engine = ScrollCaptureEngine(previewSize: CGSize(width: 120, height: 300))
        let first = await engine.add(FrozenImage(viewport.frame(page, at: 0)))
        #expect(first.result == .first)
        #expect(first.preview?.width == 120)
        #expect(first.preview?.height == 150)
        let same = await engine.add(FrozenImage(viewport.frame(page, at: 0)))
        #expect(same.result == nil)      // same pixels: not fed to the stitcher
        #expect(same.preview == nil)
        let moved = await engine.add(FrozenImage(viewport.frame(page, at: 200)))
        #expect(moved.result == .accepted(offset: 200, added: 200))
        #expect(moved.height == 500)
        #expect(moved.frames == 2)
        #expect(moved.preview?.height == 250)
        let further = await engine.add(FrozenImage(viewport.frame(page, at: 400)))
        #expect(further.height == 700)
        #expect(further.preview?.height == 300)   // 600 rows: the box is full
        let beyond = await engine.add(FrozenImage(viewport.frame(page, at: 550)))
        #expect(beyond.height == 850)
        #expect(beyond.preview == nil)           // the visible top did not change
        let result = try #require(await engine.finish())
        #expect(result.image.height == 850)
    }
}
