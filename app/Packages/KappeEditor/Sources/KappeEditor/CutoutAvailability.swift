// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CryptoKit
import Foundation

/// Where the editor's background object detection for Cut out stands. It runs once when the editor opens,
/// on the original image.
public enum CutoutDetection: Equatable, Sendable {
    /// Not started, or still running.
    case detecting
    /// Vision found this many separate objects (at least one).
    case found(Int)
    /// Vision found no separate object.
    case nothing

    /// The outcome of a detection that returned `count` objects.
    public init(count: Int) { self = count > 0 ? .found(count) : .nothing }
}

/// The Cut out rail button: its look, its tooltip and what a click does.
public enum CutoutAvailability: Equatable, Sendable {
    /// Settings › Intelligence › "Click to cut out" is off: unchanged from before (disabled, its own tooltip).
    case off
    case detecting
    case found
    case nothing

    public init(enabled: Bool, detection: CutoutDetection) {
        guard enabled else { self = .off; return }
        switch detection {
        case .detecting: self = .detecting
        case .found: self = .found
        case .nothing: self = .nothing
        }
    }

    /// The sentence for an image with nothing to lift: the dimmed button's tooltip and the toast after a click.
    public static let nothingMessage = "Cut out works on photos, people, products and logos. This image has no separate object to lift."
    /// `nothingMessage` in the toast's two parts: the title, then the detail in the secondary colour.
    public static let nothingToast = (title: "Cut out works on photos, people, products and logos.",
                                      detail: "This image has no separate object to lift.")
    public static let offMessage = "Cut out is off in Settings › Intelligence."

    /// Drawn in the rail's disabled style (Ink 3).
    public var isDimmed: Bool { self == .off || self == .nothing }
    /// The button takes clicks. Switched off, it is disabled as before; with nothing found it is dimmed but
    /// a click explains why instead of opening the tool.
    public var takesClicks: Bool { self != .off }
    /// Clicking (or the shortcut) opens the tool.
    public var opensTool: Bool { self == .detecting || self == .found }

    public func tooltip(shortcut: Character?) -> String {
        switch self {
        case .off: Self.offMessage
        case .detecting: "Cut out: finding objects…"
        case .found: "Cut out: lift an object from the image" + (shortcut.map { " (\(String($0).uppercased()))" } ?? "")
        case .nothing: Self.nothingMessage
        }
    }
}

/// The detection result per capture, kept while Kappe runs so reopening the editor does not detect again.
/// An entry is only used while the original's fingerprint matches: a changed original is detected again.
@MainActor
public final class CutoutDetectionCache<Value> {
    private struct Entry {
        let fingerprint: String
        let value: Value
    }

    private var entries: [UUID: Entry] = [:]
    private var order: [UUID] = []
    private let limit: Int

    /// Results are masks at the original's size, so only the last few captures are kept.
    public init(limit: Int = 4) { self.limit = max(1, limit) }

    public func value(for id: UUID, fingerprint: String) -> Value? {
        guard let entry = entries[id], entry.fingerprint == fingerprint else { return nil }
        touch(id)
        return entry.value
    }

    public func store(_ value: Value, for id: UUID, fingerprint: String) {
        entries[id] = Entry(fingerprint: fingerprint, value: value)
        touch(id)
        while order.count > limit { entries[order.removeFirst()] = nil }
    }

    public var count: Int { entries.count }

    private func touch(_ id: UUID) {
        order.removeAll { $0 == id }
        order.append(id)
    }
}

/// A digest of an image's size and pixels, to tell whether the original changed.
public enum ImageFingerprint {
    public static func of(_ image: CGImage) -> String {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        var hash = SHA256()
        withUnsafeBytes(of: (w, h)) { hash.update(bufferPointer: $0) }
        if drawn { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
