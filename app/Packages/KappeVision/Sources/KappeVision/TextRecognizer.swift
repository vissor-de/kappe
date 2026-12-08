// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Reads the text in an image with Vision: accurate level, language correction, automatic language
/// detection. Vision's text recognition runs on this Mac; nothing is sent anywhere.
public enum TextRecognizer {
    /// Larger images are scaled down so the long edge is at most this many pixels, except tall ones
    /// (scrolling captures): those keep their resolution and are read in strips.
    public static let maxLongEdge = 4096
    /// Strips of a tall image: at most this many rows each…
    public static let stripHeight = 4096
    /// …overlapping by this many, so a line cut by one strip's edge is whole in the next.
    public static let stripOverlap = 200

    public enum Failure: Error, Equatable {
        case unreadable
    }

    /// Recognised lines joined with newlines, top to bottom. Empty when the image has no text.
    public static func recognize(fileAt url: URL) throws -> String {
        guard let image = loadImage(url) else { throw Failure.unreadable }
        return try recognize(image)
    }

    public static func recognize(_ image: CGImage) throws -> String {
        try recognizeLines(image).map(\.text).joined(separator: "\n")
    }

    /// One recognised line: its text and where it is.
    public struct Line: Codable, Equatable, Sendable {
        public let text: String
        /// Normalised to the image (0…1), origin bottom left, as Vision reports it.
        public let box: CGRect
        /// The line's words (runs without white space), each with its own box. Smart redaction narrows
        /// a match inside a line to these.
        public var words: [Word]

        public init(text: String, box: CGRect, words: [Word] = []) {
            self.text = text
            self.box = box
            self.words = words
        }
    }

    /// A word of a line: its UTF-16 range in the line's text and its box (normalised, origin bottom left).
    public struct Word: Codable, Equatable, Sendable {
        public let start: Int
        public let length: Int
        public let box: CGRect

        public init(start: Int, length: Int, box: CGRect) {
            self.start = start
            self.length = length
            self.box = box
        }

        public var end: Int { start + length }
    }

    /// The lines in reading order (Vision's order), with their boxes. Grab text draws the boxes.
    /// An image taller than `stripHeight` is read in full-resolution strips; boxes are always relative to the
    /// whole image.
    public static func recognizeLines(_ image: CGImage) throws -> [Line] {
        guard image.height > stripHeight else { return try recognizeWhole(image) }
        var read: [(Strip, [Line])] = []
        for strip in strips(height: image.height) {
            guard let part = image.cropping(to: CGRect(x: 0, y: strip.top, width: image.width, height: strip.height)) else { continue }
            read.append((strip, try recognizeWhole(part)))
        }
        return merge(read, imageHeight: image.height)
    }

    /// One strip of a tall image, in pixel rows from the top.
    struct Strip: Equatable {
        let top: Int
        let height: Int
        var bottom: Int { top + height }
    }

    /// Strips of at most `stripHeight` rows, each starting `overlap` rows before the previous one ends;
    /// the last ends at the bottom of the image.
    static func strips(height: Int, stripHeight: Int = stripHeight, overlap: Int = stripOverlap) -> [Strip] {
        var result: [Strip] = []
        var top = 0
        while true {
            result.append(Strip(top: top, height: min(stripHeight, height - top)))
            if top + stripHeight >= height { return result }
            top += stripHeight - overlap
        }
    }

    /// The strips' lines in one list, top to bottom, boxes relative to the whole image. A line read by two
    /// neighbouring strips (it lies in their overlap) is kept once: the reading farther from its strip's cut
    /// edge, so a line one strip saw cut in half comes from the strip that saw it whole.
    static func merge(_ read: [(Strip, [Line])], imageHeight: Int) -> [Line] {
        let total = Double(imageHeight)
        struct Candidate { var line: Line; var edgeDistance: Double }
        var kept: [Candidate] = []
        var previousStart = 0 // index in `kept` of the previous strip's first line
        for (index, (strip, lines)) in read.enumerated() {
            let h = Double(strip.height)
            func map(_ box: CGRect) -> CGRect {
                // Normalised to the strip, origin bottom left → normalised to the image, origin bottom left.
                let bottomFromTop = Double(strip.top) + (1 - box.minY) * h
                return CGRect(x: box.minX, y: 1 - bottomFromTop / total, width: box.width, height: box.height * h / total)
            }
            let start = kept.count
            for line in lines {
                let mapped = Line(text: line.text, box: map(line.box),
                                  words: line.words.map { Word(start: $0.start, length: $0.length, box: map($0.box)) })
                let centre = Double(strip.top) + (1 - line.box.midY) * h
                let fromTop = index == 0 ? .infinity : centre - Double(strip.top)
                let fromBottom = index == read.count - 1 ? .infinity : Double(strip.bottom) - centre
                let candidate = Candidate(line: mapped, edgeDistance: min(fromTop, fromBottom))
                if let twin = kept[previousStart..<start].firstIndex(where: { sameLine($0.line.box, mapped.box) }) {
                    if candidate.edgeDistance > kept[twin].edgeDistance { kept[twin] = candidate }
                } else {
                    kept.append(candidate)
                }
            }
            previousStart = start
        }
        return kept.map(\.line)
    }

    /// Two readings of one line: their boxes overlap by at least half of the smaller one, across and down.
    static func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        guard !overlap.isNull else { return false }
        return overlap.height >= 0.5 * min(a.height, b.height) && overlap.width >= 0.5 * min(a.width, b.width)
    }

    private static func recognizeWhole(_ image: CGImage) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map {
                Line(text: $0.string, box: observation.boundingBox, words: words(of: $0, lineBox: observation.boundingBox))
            }
        }
    }

    /// Each white-space separated run of the candidate with Vision's box for exactly that range
    /// (`VNRecognizedText.boundingBox(for:)`); the line's box when Vision has none for it.
    static func words(of candidate: VNRecognizedText, lineBox: CGRect) -> [Word] {
        let text = candidate.string
        var words: [Word] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else { index = text.index(after: index); continue }
            var end = index
            while end < text.endIndex, !text[end].isWhitespace { end = text.index(after: end) }
            let box = (try? candidate.boundingBox(for: index..<end))?.boundingBox ?? lineBox
            let start = text.utf16.distance(from: text.utf16.startIndex, to: index.samePosition(in: text.utf16) ?? text.utf16.startIndex)
            let length = text.utf16.distance(from: index.samePosition(in: text.utf16) ?? text.utf16.startIndex,
                                             to: end.samePosition(in: text.utf16) ?? text.utf16.endIndex)
            words.append(Word(start: start, length: length, box: box))
            index = end
        }
        return words
    }

    /// The image at full size, or scaled down to `maxLongEdge` when larger. A tall image (taller than
    /// wide, past `maxLongEdge`) keeps its full height and is only narrowed to `maxLongEdge` when wider:
    /// `recognizeLines` reads it in strips.
    public static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let tall = height > maxLongEdge && height > width
        if max(width, height) <= maxLongEdge || (tall && width <= maxLongEdge) {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let longEdge = tall ? Int((Double(height) * Double(maxLongEdge) / Double(width)).rounded(.up)) : maxLongEdge
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
