// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeEditor
import Testing

private func image(width: Int = 8, height: Int = 6, red: CGFloat) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: red, green: 0.3, blue: 0.3, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

@Suite struct CutoutAvailabilityTests {
    @Test func detecting() {
        let a = CutoutAvailability(enabled: true, detection: .detecting)
        #expect(a == .detecting)
        #expect(!a.isDimmed && a.takesClicks && a.opensTool)
        #expect(a.tooltip(shortcut: "k") == "Cut out: finding objects…")
    }

    @Test func objectsFound() {
        let a = CutoutAvailability(enabled: true, detection: .found(3))
        #expect(a == .found)
        #expect(!a.isDimmed && a.takesClicks && a.opensTool)
        #expect(a.tooltip(shortcut: "k") == "Cut out: lift an object from the image (K)")
        #expect(a.tooltip(shortcut: nil) == "Cut out: lift an object from the image")
        #expect(EditorTool.cutout.key == "k")
        // K is Cut out's alone.
        #expect(EditorTool.allCases.filter { $0.key == "k" } == [.cutout])
    }

    @Test func nothingFound() {
        let a = CutoutAvailability(enabled: true, detection: .nothing)
        #expect(a == .nothing)
        // Dimmed, but a click is taken: it explains instead of opening the tool.
        #expect(a.isDimmed && a.takesClicks && !a.opensTool)
        #expect(a.tooltip(shortcut: "k") == "Cut out works on photos, people, products and logos. This image has no separate object to lift.")
        let toast = CutoutAvailability.nothingToast
        #expect("\(toast.title) \(toast.detail)" == CutoutAvailability.nothingMessage)
    }

    @Test func switchedOffWinsOverDetection() {
        for detection in [CutoutDetection.detecting, .found(1), .nothing] {
            let a = CutoutAvailability(enabled: false, detection: detection)
            #expect(a == .off)
            #expect(a.isDimmed && !a.takesClicks && !a.opensTool)
            #expect(a.tooltip(shortcut: "k") == "Cut out is off in Settings › Intelligence.")
        }
    }

    @Test func detectionOutcomeFromCount() {
        #expect(CutoutDetection(count: 0) == .nothing)
        #expect(CutoutDetection(count: 2) == .found(2))
    }
}

@Suite @MainActor struct CutoutDetectionCacheTests {
    @Test func reusesTheResultWhileTheOriginalIsUnchanged() {
        let cache = CutoutDetectionCache<Int>()
        let id = UUID()
        let original = ImageFingerprint.of(image(red: 0.5))
        cache.store(2, for: id, fingerprint: original)
        // Reopened with the same original (a fresh decode of the same pixels).
        #expect(cache.value(for: id, fingerprint: ImageFingerprint.of(image(red: 0.5))) == 2)
        #expect(cache.value(for: UUID(), fingerprint: original) == nil)
    }

    @Test func aChangedOriginalIsDetectedAgain() {
        let cache = CutoutDetectionCache<Int>()
        let id = UUID()
        let before = ImageFingerprint.of(image(red: 0.5))
        let after = ImageFingerprint.of(image(red: 0.9))
        let resized = ImageFingerprint.of(image(width: 6, height: 8, red: 0.5))
        #expect(before != after && before != resized)
        cache.store(2, for: id, fingerprint: before)
        #expect(cache.value(for: id, fingerprint: after) == nil)
        #expect(cache.value(for: id, fingerprint: resized) == nil)
        cache.store(0, for: id, fingerprint: after)
        #expect(cache.value(for: id, fingerprint: after) == 0)
        #expect(cache.value(for: id, fingerprint: before) == nil)
        #expect(cache.count == 1)
    }

    @Test func keepsOnlyTheMostRecentCaptures() {
        let cache = CutoutDetectionCache<Int>(limit: 2)
        let a = UUID(), b = UUID(), c = UUID()
        cache.store(1, for: a, fingerprint: "x")
        cache.store(2, for: b, fingerprint: "x")
        _ = cache.value(for: a, fingerprint: "x")   // a is used again, so b is the oldest
        cache.store(3, for: c, fingerprint: "x")
        #expect(cache.count == 2)
        #expect(cache.value(for: a, fingerprint: "x") == 1)
        #expect(cache.value(for: b, fingerprint: "x") == nil)
        #expect(cache.value(for: c, fingerprint: "x") == 3)
    }
}
