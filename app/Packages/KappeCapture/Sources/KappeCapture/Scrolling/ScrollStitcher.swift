// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Vision

/// Stitches frames of one screen region, taken while its content scrolls, into one tall image
/// (Phase 12, spike S3).
///
/// - Each new frame is compared with the last accepted one. Offset candidates come from Vision's
///   translational registration and from rows that match exactly; every candidate is confirmed by a
///   row-difference check over the whole overlap. A frame whose best offset fails the check is
///   rejected and the earlier frame stays the reference for the next one.
/// - Sticky bands: rows at the top and bottom that stay identical while the content moves (sticky
///   headers, footers, toolbars). The top band appears once at the top of the result (from the first
///   frame), the bottom band once at the bottom (from the lowest frame); in between they are left out.
/// - Native pixels; at most `maxHeight` rows. A frame that would go past it is refused and
///   `reachedLimit` is set.
/// - Scrolling back up is followed (the reference moves) but adds nothing: only new rows below the
///   stitched part are added.
///
/// Not thread-safe: use it from one task or queue.
public final class ScrollStitcher {
    public static let maxHeight = 20_000
    /// Rows the two frames must share for an offset to count.
    public static let minOverlap = 12
    /// The overlap check: a row differs when its mean luminance difference is above `rowTolerance`
    /// (0…255); at most `maxDifferingRows` of the overlap rows may differ, and the mean over all rows
    /// must stay under `meanTolerance`.
    public static let rowTolerance = 6.0
    public static let maxDifferingRows = 0.02
    public static let meanTolerance = 2.0

    public enum FrameResult: Equatable, Sendable {
        case first
        /// Same content as the reference (no movement).
        case unchanged
        /// Moved by `offset` rows (positive: content moved up, the page scrolled down); `added` new rows.
        case accepted(offset: Int, added: Int)
        /// No offset passed the overlap check, or the frame has another size.
        case rejected
        /// The result would be taller than `maxHeight`: the frame is not used.
        case limitReached
    }

    public let maxHeight: Int
    public private(set) var width = 0
    public private(set) var frameHeight = 0
    public private(set) var reachedLimit = false
    /// Frames that added to the result (the first one included).
    public private(set) var acceptedFrames = 0
    /// Sticky band heights seen so far: the smallest identical band over every move.
    public private(set) var stickyTop = 0
    public private(set) var stickyBottom = 0
    /// Row positions in the result where a frame's new rows begin (the joins).
    public private(set) var seams: [Int] = []

    /// Rows written so far, `width * 4` bytes each.
    private var canvas: [UInt8] = []
    private var canvasRows = 0
    private var reference: Frame?
    /// The frame lowest in the page: its rows go into the canvas once a lower one arrives, the rest at the end.
    private var deepest: Frame?
    private var movedPairs = 0
    /// Columns at the right edge left out of comparisons: overlay scroll bars appear there while scrolling.
    private var margin = 0

    public init(maxHeight: Int = ScrollStitcher.maxHeight) {
        self.maxHeight = maxHeight
    }

    /// Height of the result if it were finished now.
    public var height: Int {
        guard let deepest else { return canvasRows }
        return max(canvasRows, deepest.y + frameHeight)
    }

    // MARK: Frames

    final class Frame {
        let pixels: [UInt8]      // RGBA, premultiplied, rows top to bottom
        let luma: [UInt8]
        let hashes: [UInt64]
        let image: CGImage
        var y = 0                // top of the frame in result rows
        var topExclude = 0       // rows at the top not written (the sticky band) except for the first frame

        init(pixels: [UInt8], luma: [UInt8], hashes: [UInt64], image: CGImage) {
            self.pixels = pixels
            self.luma = luma
            self.hashes = hashes
            self.image = image
        }
    }

    @discardableResult
    public func add(_ image: CGImage) -> FrameResult {
        if reachedLimit { return .limitReached }
        if reference == nil {
            width = image.width
            frameHeight = image.height
            margin = min(32, width / 10)
            guard width > 0, frameHeight > Self.minOverlap, let frame = makeFrame(image) else { return .rejected }
            reference = frame
            deepest = frame
            acceptedFrames = 1
            seams = [0]
            return .first
        }
        guard image.width == width, image.height == frameHeight, let frame = makeFrame(image), let reference else { return .rejected }
        if frame.hashes == reference.hashes { return .unchanged }

        let top = identicalRows(reference, frame, fromTop: true)
        let bottom = identicalRows(reference, frame, fromTop: false)
        guard let offset = bestOffset(reference, frame, top: top, bottom: bottom) else { return .rejected }
        if offset == 0 { return .unchanged }

        frame.y = reference.y + offset
        frame.topExclude = top
        if frame.y + frameHeight > maxHeight {
            reachedLimit = true
            return .limitReached
        }
        movedPairs += 1
        stickyTop = movedPairs == 1 ? top : min(stickyTop, top)
        stickyBottom = movedPairs == 1 ? bottom : min(stickyBottom, bottom)

        var added = 0
        if let deepest, frame.y > deepest.y {
            let before = height
            // The old lowest frame goes in without its bottom band; the new one is now lowest.
            write(deepest, upTo: frameHeight - bottom)
            self.deepest = frame
            added = height - before
            seams.append(max(canvasRows, frame.y + frame.topExclude))
            acceptedFrames += 1
        }
        self.reference = frame
        return .accepted(offset: offset, added: added)
    }

    /// The stitched image so far: the canvas, then the lowest frame's remaining rows (its bottom band last).
    public func result() -> CGImage? {
        guard let deepest, width > 0 else { return nil }
        var rows = canvas
        var count = canvasRows
        let start = max(deepest.topExclude, count - deepest.y)
        if start < frameHeight {
            let rowBytes = width * 4
            rows.append(contentsOf: deepest.pixels[(start * rowBytes)..<(frameHeight * rowBytes)])
            count += frameHeight - start
        }
        return Self.image(rows, width: width, height: count, like: deepest.image)
    }

    /// The first `rows` rows of `result()` (fewer if the result is shorter), without copying the rest:
    /// the live preview shows the top of the page.
    public func top(rows: Int) -> CGImage? {
        guard let deepest, width > 0, rows > 0 else { return nil }
        let rowBytes = width * 4
        if rows <= canvasRows {
            return Self.image(Array(canvas[0..<(rows * rowBytes)]), width: width, height: rows, like: deepest.image)
        }
        var out = canvas
        let start = max(deepest.topExclude, canvasRows - deepest.y)
        let end = min(frameHeight, start + rows - canvasRows)
        if start < end { out.append(contentsOf: deepest.pixels[(start * rowBytes)..<(end * rowBytes)]) }
        return Self.image(out, width: width, height: out.count / rowBytes, like: deepest.image)
    }

    /// Writes `frame`'s rows from its sticky top band (or the canvas end) to `end`, below the canvas.
    private func write(_ frame: Frame, upTo end: Int) {
        let start = max(frame.topExclude, canvasRows - frame.y)
        guard start < end else { return }
        let rowBytes = width * 4
        // Rows between the canvas end and the frame's first new row cannot happen with an overlap; keep
        // the canvas continuous anyway.
        let gap = frame.y + start - canvasRows
        if gap > 0 {
            canvas.append(contentsOf: [UInt8](repeating: 0, count: gap * rowBytes))
            canvasRows += gap
        }
        canvas.append(contentsOf: frame.pixels[(start * rowBytes)..<(end * rowBytes)])
        canvasRows += end - start
    }

    // MARK: Matching

    /// Rows that are the same in both frames at the same place, counted from the top or the bottom.
    private func identicalRows(_ a: Frame, _ b: Frame, fromTop: Bool) -> Int {
        var count = 0
        let h = frameHeight
        while count < h {
            let row = fromTop ? count : h - 1 - count
            guard a.hashes[row] == b.hashes[row] else { break }
            count += 1
        }
        return count
    }

    /// The offset of `new` against `ref` that passes the overlap check with the smallest difference.
    func bestOffset(_ ref: Frame, _ new: Frame, top: Int, bottom: Int) -> Int? {
        let h = frameHeight
        guard h - top - bottom > Self.minOverlap else { return nil }
        var candidates: [Int: Int] = [0: 0]   // offset: votes
        for (offset, votes) in rowVotes(ref, new, top: top, bottom: bottom) { candidates[offset, default: 0] += votes }
        if let vision = visionOffset(ref, new) {
            for d in [vision, -vision] { candidates[d, default: 0] += 0 }
        }
        var best: (offset: Int, mean: Double, votes: Int)?
        for (offset, votes) in candidates {
            guard let mean = overlapDifference(ref, new, offset: offset, top: top, bottom: bottom) else { continue }
            if let b = best {
                let better = mean < b.mean - 0.01
                    || (abs(mean - b.mean) <= 0.01 && (votes > b.votes || (votes == b.votes && abs(offset) < abs(b.offset))))
                if !better { continue }
            }
            best = (offset, mean, votes)
        }
        return best?.offset
    }

    /// Offsets suggested by stretches of `window` rows of `new` that equal a stretch of `ref` exactly.
    /// Single rows repeat within a frame (blank lines, the rows of one line of text), stretches far less;
    /// stretches that still occur often fit any offset and are left out. The four best-voted offsets.
    static let window = 8

    private func rowVotes(_ ref: Frame, _ new: Frame, top: Int, bottom: Int) -> [(Int, Int)] {
        let lo = top, hi = frameHeight - bottom - Self.window
        guard hi > lo else { return [] }
        func stretch(_ f: Frame, _ row: Int) -> UInt64? {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            var varied = false
            for r in row..<(row + Self.window) {
                hash = (hash ^ f.hashes[r]) &* 0x100_0000_01b3
                if f.hashes[r] != f.hashes[row] { varied = true }
            }
            return varied ? hash : nil
        }
        var where_: [UInt64: [Int]] = [:]
        for row in lo...hi { if let h = stretch(ref, row) { where_[h, default: []].append(row) } }
        var votes: [Int: Int] = [:]
        for row in lo...hi {
            guard let h = stretch(new, row), let rows = where_[h], rows.count <= 4 else { continue }
            for refRow in rows { votes[refRow - row, default: 0] += 1 }
        }
        return votes.sorted { $0.value > $1.value || ($0.value == $1.value && abs($0.key) < abs($1.key)) }.prefix(4).map { ($0.key, $0.value) }
    }

    /// Vision's estimate of the vertical move, in rows (sign as Vision reports it; both signs are tried).
    private func visionOffset(_ ref: Frame, _ new: Frame) -> Int? {
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: new.image)
        let handler = VNImageRequestHandler(cgImage: ref.image)
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first as? VNImageTranslationAlignmentObservation else { return nil }
        let ty = Int(observation.alignmentTransform.ty.rounded())
        return ty == 0 ? nil : ty
    }

    /// Mean luminance difference over the rows both frames show at `offset` (new row r is ref row r + offset),
    /// outside the sticky bands; nil when the overlap is too small or the check fails.
    func overlapDifference(_ ref: Frame, _ new: Frame, offset: Int, top: Int, bottom: Int) -> Double? {
        let h = frameHeight
        let lo = max(top, top - offset), hi = min(h - bottom, h - bottom - offset)
        let rows = hi - lo
        guard rows >= Self.minOverlap else { return nil }
        let w = width, cols = max(1, w - margin)
        var total = 0.0
        var differing = 0
        let allowed = Int((Double(rows) * Self.maxDifferingRows).rounded(.down))
        ref.luma.withUnsafeBufferPointer { a in
            new.luma.withUnsafeBufferPointer { b in
                for r in lo..<hi {
                    let rowA = (r + offset) * w, rowB = r * w
                    var sum = 0
                    var x = 0
                    while x < cols {
                        sum += abs(Int(a[rowA + x]) - Int(b[rowB + x]))
                        x += 2
                    }
                    let mean = Double(sum) / Double((cols + 1) / 2)
                    total += mean
                    if mean > Self.rowTolerance { differing += 1 }
                    if differing > allowed { break }
                }
            }
        }
        guard differing <= allowed else { return nil }
        let mean = total / Double(rows)
        return mean <= Self.meanTolerance ? mean : nil
    }

    // MARK: Pixels

    private func makeFrame(_ image: CGImage) -> Frame? {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                ?? CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var luma = [UInt8](repeating: 0, count: w * h)
        var hashes = [UInt64](repeating: 0, count: h)
        let cols = max(1, w - min(32, w / 10))
        pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var hash: UInt64 = 0xcbf2_9ce4_8422_2325
                let row = y * w
                for x in 0..<w {
                    let i = (row + x) * 4
                    let r = Int(p[i]), g = Int(p[i + 1]), b = Int(p[i + 2])
                    luma[row + x] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
                    if x < cols {
                        hash = (hash ^ UInt64(p[i])) &* 0x100_0000_01b3
                        hash = (hash ^ UInt64(p[i + 1])) &* 0x100_0000_01b3
                        hash = (hash ^ UInt64(p[i + 2])) &* 0x100_0000_01b3
                    }
                }
                hashes[y] = hash
            }
        }
        return Frame(pixels: pixels, luma: luma, hashes: hashes, image: image)
    }

    static func image(_ rows: [UInt8], width: Int, height: Int, like source: CGImage) -> CGImage? {
        guard height > 0 else { return nil }
        let space = source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(rows) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
