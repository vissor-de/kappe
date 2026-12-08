// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CryptoKit
import Foundation

/// A private item the editor offers to hide.
public struct RedactionSuggestion: Equatable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable {
        /// SecretDetectors (Phase 9).
        case rules
        /// The Apple Intelligence pass (Phase 10).
        case intelligence
    }

    /// Stable for the same item in the same capture: dismissals are stored under it. A hash, so the
    /// edit JSON never holds the private text itself.
    public let id: String
    public let kind: RedactionKind
    /// What was found, on one line.
    public let text: String
    /// One box per line the item covers: normalised to the image (0…1), origin top left, not padded.
    public let boxes: [CGRect]
    public let source: Source

    public init(kind: RedactionKind, text: String, boxes: [CGRect], source: Source) {
        self.kind = kind
        self.text = text
        self.boxes = boxes
        self.source = source
        id = Self.fingerprint(kind: kind, text: text, boxes: boxes)
    }

    /// The boxes in image points (origin top left), padded by `padding` points and kept inside the image.
    public func rects(in imageSize: CGSize, padding: CGFloat = RedactionGeometry.padding) -> [CGRect] {
        boxes.map { RedactionGeometry.rect($0, imageSize: imageSize, padding: padding) }.filter { !$0.isEmpty }
    }

    /// SHA-256 of the kind, the text and where it is (to a thousandth of the image), first 16 hex digits.
    public static func fingerprint(kind: RedactionKind, text: String, boxes: [CGRect]) -> String {
        let place = boxes.first.map { String(format: "%.3f,%.3f", $0.minX, $0.minY) } ?? ""
        let digest = SHA256.hash(data: Data("\(kind.rawValue)|\(text)|\(place)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether two suggestions are about the same place (any pair of boxes sharing over half of the smaller).
    public func overlaps(_ other: RedactionSuggestion) -> Bool {
        for a in boxes {
            for b in other.boxes {
                let shared = a.intersection(b)
                guard !shared.isNull else { continue }
                let smaller = min(a.width * a.height, b.width * b.height)
                if smaller > 0, shared.width * shared.height > smaller / 2 { return true }
            }
        }
        return false
    }
}

/// One way of finding private items in recognised text. The rule-based detectors are the first;
/// Phase 10 adds an Apple Intelligence pass (names, addresses, customer data) returning the same type.
public protocol RedactionPass: Sendable {
    func suggestions(for lines: [TextRecognizer.Line]) async throws -> [RedactionSuggestion]
}

/// SecretDetectors over the recognised lines, each match narrowed to the words it covers.
public struct RuleBasedRedactionPass: RedactionPass {
    public init() {}

    public func suggestions(for lines: [TextRecognizer.Line]) async throws -> [RedactionSuggestion] {
        Self.suggestions(lines)
    }

    /// The lines are joined with newlines, so an address over two lines is found; a match is then cut
    /// back into one box per line.
    public static func suggestions(_ lines: [TextRecognizer.Line]) -> [RedactionSuggestion] {
        let text = RedactionText(lines)
        return SecretDetectors.detect(in: text.full).compactMap { match in
            text.suggestion(kind: match.kind, range: match.range, source: .rules)
        }
    }
}

/// The recognised lines joined with newlines, and the way back from a range of that text to the word boxes.
/// Shared by the rule-based pass and the Apple Intelligence pass.
public struct RedactionText: Sendable {
    public let lines: [TextRecognizer.Line]
    /// The lines joined with "\n".
    public let full: String
    /// Where each line starts in `full`, in UTF-16 units.
    let starts: [Int]

    public init(_ lines: [TextRecognizer.Line]) {
        var starts: [Int] = []
        var full = ""
        var offset = 0
        for (i, line) in lines.enumerated() {
            starts.append(offset)
            full += line.text
            offset += (line.text as NSString).length
            if i < lines.count - 1 {
                full += "\n"
                offset += 1
            }
        }
        self.lines = lines
        self.full = full
        self.starts = starts
    }

    /// One box per line the UTF-16 `range` of `full` covers, narrowed to its words; top-left normalised.
    public func boxes(for range: NSRange) -> [CGRect] {
        var boxes: [CGRect] = []
        for (i, line) in lines.enumerated() {
            let lineRange = NSRange(location: starts[i], length: (line.text as NSString).length)
            let shared = NSIntersectionRange(range, lineRange)
            guard shared.length > 0 else { continue }
            let local = NSRange(location: shared.location - starts[i], length: shared.length)
            if let box = RedactionGeometry.box(for: local, in: line) { boxes.append(RedactionGeometry.flipped(box)) }
        }
        return boxes
    }

    /// A suggestion for `range` of `full` (its text on one line), or nil when it covers no word.
    public func suggestion(kind: RedactionKind, range: NSRange, source: RedactionSuggestion.Source) -> RedactionSuggestion? {
        let boxes = boxes(for: range)
        guard !boxes.isEmpty else { return nil }
        let text = (full as NSString).substring(with: range).replacingOccurrences(of: "\n", with: " ")
        return RedactionSuggestion(kind: kind, text: text, boxes: boxes, source: source)
    }
}

/// Runs the passes in order; a later pass's suggestion for a place already covered is dropped.
public struct RedactionScanner: Sendable {
    public var passes: [any RedactionPass]

    public init(passes: [any RedactionPass] = [RuleBasedRedactionPass()]) {
        self.passes = passes
    }

    /// Sorted by kind (the list order of RedactionKind), then top to bottom, left to right.
    public func scan(_ lines: [TextRecognizer.Line]) async -> [RedactionSuggestion] {
        var result: [RedactionSuggestion] = []
        for pass in passes {
            let found = (try? await pass.suggestions(for: lines)) ?? []
            result = Self.merge(result, found)
        }
        return result
    }

    /// `base` with the suggestions of `added` that cover no place already in it (so an earlier pass, the
    /// rule-based one, wins), sorted.
    public static func merge(_ base: [RedactionSuggestion], _ added: [RedactionSuggestion]) -> [RedactionSuggestion] {
        var result = base
        for suggestion in added where !result.contains(where: { $0.id == suggestion.id || $0.overlaps(suggestion) }) {
            result.append(suggestion)
        }
        return sorted(result)
    }

    /// By kind (the list order of RedactionKind), then top to bottom, left to right.
    public static func sorted(_ result: [RedactionSuggestion]) -> [RedactionSuggestion] {
        let order = Dictionary(uniqueKeysWithValues: RedactionKind.allCases.enumerated().map { ($1, $0) })
        return result.sorted {
            let a = $0.boxes.first ?? .zero, b = $1.boxes.first ?? .zero
            return (order[$0.kind] ?? 0, a.minY, a.minX) < (order[$1.kind] ?? 0, b.minY, b.minX)
        }
    }
}

/// Box narrowing and conversion to image points.
public enum RedactionGeometry {
    /// Padding around every box, in image points.
    public static let padding: CGFloat = 2

    /// The part of `line` that the UTF-16 `range` of its text covers, normalised with Vision's bottom-left
    /// origin. Words fully inside the range count whole; a word only partly inside is cut in proportion
    /// to its characters. Without words, the line's box is cut the same way.
    public static func box(for range: NSRange, in line: TextRecognizer.Line) -> CGRect? {
        let words = line.words.isEmpty
            ? [TextRecognizer.Word(start: 0, length: (line.text as NSString).length, box: line.box)]
            : line.words
        var result: CGRect?
        for word in words where word.length > 0 {
            let lo = max(range.location, word.start), hi = min(NSMaxRange(range), word.end)
            guard hi > lo else { continue }
            let f0 = CGFloat(lo - word.start) / CGFloat(word.length), f1 = CGFloat(hi - word.start) / CGFloat(word.length)
            let part = CGRect(x: word.box.minX + word.box.width * f0, y: word.box.minY,
                              width: word.box.width * (f1 - f0), height: word.box.height)
            result = result?.union(part) ?? part
        }
        return result
    }

    /// Bottom-left normalised (Vision) to top-left normalised, and back.
    public static func flipped(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }

    /// A top-left normalised box in image points, grown by `padding` on every side, inside the image.
    public static func rect(_ normalized: CGRect, imageSize: CGSize, padding: CGFloat = padding) -> CGRect {
        let r = CGRect(x: normalized.minX * imageSize.width, y: normalized.minY * imageSize.height,
                       width: normalized.width * imageSize.width, height: normalized.height * imageSize.height)
        let clipped = r.insetBy(dx: -padding, dy: -padding).intersection(CGRect(origin: .zero, size: imageSize))
        return clipped.isNull ? .zero : clipped
    }
}
