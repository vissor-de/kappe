// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// The separate subjects Vision finds in an image (VNGenerateForegroundInstanceMaskRequest, macOS 14),
/// for Cut out in the editor: which one is under the pointer, where each one is, and the soft mask of any
/// set of them at the image's full size. Independent of Apple Intelligence.
public final class ForegroundInstances: @unchecked Sendable {
    /// The instances, numbered from 1 (0 is the background).
    public let instances: [Int]
    /// Vision's label map: one instance number per cell, rows top to bottom.
    let labels: [UInt8]
    let labelWidth: Int
    let labelHeight: Int
    /// Each instance's box, normalised to the image, origin top left (from the label map).
    public let boxes: [Int: CGRect]

    private let observation: VNInstanceMaskObservation
    private let handler: VNImageRequestHandler
    private let lock = NSLock()

    public enum Failure: Error {
        case noMask
    }

    /// Runs the request (about a second; call it off the main thread). nil: no subject found.
    public static func detect(in image: CGImage) throws -> ForegroundInstances? {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return nil }
        return try ForegroundInstances(observation: observation, handler: handler)
    }

    private init(observation: VNInstanceMaskObservation, handler: VNImageRequestHandler) throws {
        self.observation = observation
        self.handler = handler
        instances = observation.allInstances.sorted()
        let buffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure.noMask }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var labels = [UInt8](repeating: 0, count: w * h)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            for x in 0..<w { labels[y * w + x] = bytes[y * stride + x] }
        }
        self.labels = labels
        labelWidth = w
        labelHeight = h
        boxes = Self.boxes(labels: labels, width: w, height: h)
    }

    /// The instance under a point normalised to the image (origin top left); nil over the background.
    public func instance(at point: CGPoint) -> Int? {
        Self.label(at: point, labels: labels, width: labelWidth, height: labelHeight)
    }

    /// The soft mask of `instances` at the image's size: one byte per pixel, rows top to bottom, 0…255.
    public func mask(for instances: Set<Int>) throws -> (width: Int, height: Int, values: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        let buffer = try observation.generateScaledMaskForImage(forInstances: IndexSet(instances), from: handler)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure.noMask }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var values = [UInt8](repeating: 0, count: w * h)
        // OneComponent32Float, 0…1.
        for y in 0..<h {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float32.self)
            for x in 0..<w { values[y * w + x] = UInt8(max(0, min(255, (row[x] * 255).rounded()))) }
        }
        return (w, h, values)
    }

    // MARK: Label map maths (tested without Vision)

    static func label(at point: CGPoint, labels: [UInt8], width: Int, height: Int) -> Int? {
        guard width > 0, height > 0, point.x >= 0, point.y >= 0, point.x < 1, point.y < 1 else { return nil }
        let x = min(width - 1, Int(point.x * CGFloat(width))), y = min(height - 1, Int(point.y * CGFloat(height)))
        let label = Int(labels[y * width + x])
        return label == 0 ? nil : label
    }

    /// Each label's bounding box, normalised, origin top left.
    static func boxes(labels: [UInt8], width: Int, height: Int) -> [Int: CGRect] {
        var lo: [Int: (Int, Int)] = [:], hi: [Int: (Int, Int)] = [:]
        for y in 0..<height {
            for x in 0..<width {
                let l = Int(labels[y * width + x])
                guard l != 0 else { continue }
                let a = lo[l] ?? (x, y), b = hi[l] ?? (x, y)
                lo[l] = (min(a.0, x), min(a.1, y))
                hi[l] = (max(b.0, x), max(b.1, y))
            }
        }
        var result: [Int: CGRect] = [:]
        for (l, a) in lo {
            guard let b = hi[l] else { continue }
            result[l] = CGRect(x: CGFloat(a.0) / CGFloat(width), y: CGFloat(a.1) / CGFloat(height),
                               width: CGFloat(b.0 - a.0 + 1) / CGFloat(width), height: CGFloat(b.1 - a.1 + 1) / CGFloat(height))
        }
        return result
    }
}
