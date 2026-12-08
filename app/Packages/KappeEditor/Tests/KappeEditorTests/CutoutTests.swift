// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
@testable import KappeEditor
import Testing
import UniformTypeIdentifiers

/// An opaque image of one colour.
private func solid(width: Int, height: Int, red: CGFloat = 1) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: red, green: 0.2, blue: 0.2, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

/// RGBA bytes of an image, rows top to bottom.
private func pixels(_ image: CGImage) -> [UInt8] {
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return bytes
}

private func alpha(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }

/// A synthetic subject: 255 in x 10…29, y 5…14 of a 40 × 30 mask, a 128 soft edge pixel at (30, 9), a faint
/// fringe (value 4, under the threshold) one pixel further out.
private func syntheticMask() -> AlphaMask {
    var mask = AlphaMask(width: 40, height: 30)
    for y in 5...14 { for x in 10...29 { mask[x, y] = 255 } }
    mask[30, 9] = 128
    for y in 4...15 { mask[9, y] = 4; mask[31, y] = 4 }
    return mask
}

@Suite struct CutoutMaskTests {
    @Test func boundsIgnoreTheFaintFringe() {
        #expect(syntheticMask().bounds() == PixelRect(x: 10, y: 5, width: 21, height: 10))
        #expect(syntheticMask().bounds(threshold: 1) == PixelRect(x: 9, y: 4, width: 23, height: 12))
        #expect(AlphaMask(width: 8, height: 8).bounds() == nil)
    }

    @Test func croppingOutsideTheMaskIsEmpty() {
        let mask = syntheticMask()
        let crop = mask.cropped(to: PixelRect(x: 28, y: -2, width: 6, height: 12))
        #expect(crop.width == 6 && crop.height == 12)
        #expect(crop[0, 0] == 0 && crop[0, 1] == 0)            // above the mask
        #expect(crop[0, 7] == 255 && crop[1, 7] == 255)        // (28, 5), (29, 5)
        #expect(crop[2, 11 - 2] == 0)                          // (30, 7)
        #expect(crop[2, 9 + 2] == 128)                         // (30, 9)
        #expect(crop[5, 9] == 0)                               // (33, 7): past the right edge
    }

    @Test func unionTakesTheLargerValue() {
        var a = AlphaMask(width: 2, height: 1), b = AlphaMask(width: 2, height: 1)
        a[0, 0] = 200; b[0, 0] = 50; b[1, 0] = 90
        #expect(a.union(b).values == [200, 90])
    }

    @Test func pngRoundTripIsExact() throws {
        let mask = syntheticMask()
        let png = try #require(mask.pngData())
        #expect(AlphaMask(pngData: png) == mask)
        let stored = try #require(CutoutMask(fullMask: mask))
        #expect(stored.bounds == PixelRect(x: 10, y: 5, width: 21, height: 10))
        #expect(stored.alphaMask == mask.cropped(to: stored.bounds))
        #expect(CutoutMask(fullMask: AlphaMask(width: 4, height: 4)) == nil)
    }
}

@Suite struct CutoutImageTests {
    @Test func outputRectWithPadding() {
        let image = PixelRect(x: 0, y: 0, width: 40, height: 30)
        let bounds = PixelRect(x: 2, y: 5, width: 20, height: 10)
        #expect(CutoutMath.outputRect(bounds: bounds, padding: 0, image: image, transparent: true) == bounds)
        // Transparent padding may reach past the image; opaque padding stops at its edge.
        #expect(CutoutMath.outputRect(bounds: bounds, padding: 4, image: image, transparent: true) == PixelRect(x: -2, y: 1, width: 28, height: 18))
        #expect(CutoutMath.outputRect(bounds: bounds, padding: 4, image: image, transparent: false) == PixelRect(x: 0, y: 1, width: 26, height: 18))
    }

    @Test func croppedToTheSubjectWithSoftAlpha() throws {
        let out = try #require(CutoutMath.image(original: solid(width: 40, height: 30), mask: syntheticMask()))
        #expect(out.width == 21 && out.height == 10)
        let px = pixels(out)
        #expect(alpha(px, width: 21, x: 0, y: 0) == 255)     // (10, 5)
        #expect(alpha(px, width: 21, x: 19, y: 9) == 255)    // (29, 14)
        let soft = alpha(px, width: 21, x: 20, y: 4)         // (30, 9): the 128 edge
        #expect(soft > 110 && soft < 145)
        #expect(alpha(px, width: 21, x: 20, y: 0) == 0)      // (30, 5): inside the bounds, not the subject
        // The colour is the original's (premultiplied, so compare where alpha is full).
        #expect(px[0] > 240 && px[1] < 70)
    }

    @Test func paddingAndOpaqueBackground() throws {
        let original = solid(width: 40, height: 30)
        let padded = try #require(CutoutMath.image(original: original, mask: syntheticMask(), padding: 3))
        #expect(padded.width == 27 && padded.height == 16)
        let px = pixels(padded)
        #expect(alpha(px, width: 27, x: 0, y: 0) == 0)
        #expect(alpha(px, width: 27, x: 3, y: 3) == 255)
        let opaque = try #require(CutoutMath.image(original: original, mask: syntheticMask(), transparent: false))
        #expect(opaque.width == 21 && opaque.height == 10)
        #expect(pixels(opaque).enumerated().filter { $0.offset % 4 == 3 }.allSatisfy { $0.element == 255 })
    }

    @Test func noSubjectNoImage() {
        #expect(CutoutMath.image(original: solid(width: 40, height: 30), mask: AlphaMask(width: 40, height: 30)) == nil)
        #expect(CutoutMath.image(original: solid(width: 40, height: 30), mask: AlphaMask(width: 10, height: 10, fill: 255)) == nil)
    }
}

@Suite struct CutoutSchemaTests {
    @Test func version3MigratesToVersion4() throws {
        let v3 = """
        {"schema":3,"imageWidth":400,"imageHeight":250,"scale":2,"crop":{"x":10,"y":20,"width":300,"height":200},
         "presentation":{"background":"light","padding":32},"dismissedRedactions":["a1b2c3d4e5f60718"],"annotations":[
          {"id":"6F1C2D3E-1111-4222-8333-944455566677","kind":"solid","start":[10,20],"end":[120,80],
           "color":"#0B0B0B","width":"regular","arrowStyle":"straight","redactionID":"a1b2c3d4e5f60718","redactionLabel":"Email"}]}
        """
        let doc = try EditDocument.decode(Data(v3.utf8))
        #expect(doc.schema == 4)
        #expect(doc.cutout == nil)
        #expect(doc.dismissedRedactions == ["a1b2c3d4e5f60718"])
        #expect(doc.crop == PixelRect(x: 10, y: 20, width: 300, height: 200))
        #expect(doc.annotations.count == 1 && doc.annotations[0].kind == .solid && doc.annotations[0].redactionLabel == "Email")
        let json = try #require(try JSONSerialization.jsonObject(with: try doc.encoded()) as? [String: Any])
        #expect(json["schema"] as? Int == 4)
        #expect(json["cutout"] == nil)
    }

    @Test func version4RoundTripsTheMask() throws {
        let stored = try #require(CutoutMask(fullMask: syntheticMask()))
        var doc = EditDocument(imageWidth: 20, imageHeight: 15, scale: 2)
        #expect(doc.isUnedited)
        doc.cutout = stored
        #expect(!doc.isUnedited)
        let back = try EditDocument.decode(try doc.encoded())
        #expect(back == doc)
        #expect(back.cutout?.alphaMask == syntheticMask().cropped(to: stored.bounds))
    }

    @MainActor
    @Test func removeBackgroundIsOneUndoStep() throws {
        let model = EditorModel(document: EditDocument(imageWidth: 20, imageHeight: 15, scale: 2))
        let stored = try #require(CutoutMask(fullMask: syntheticMask()))
        model.setCutout(stored)
        #expect(model.document.cutout == stored)
        model.undo()
        #expect(model.document.cutout == nil)
        model.redo()
        #expect(model.document.cutout == stored)
    }

    @Test func rendererDrawsThroughTheMask() throws {
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        doc.cutout = try #require(CutoutMask(fullMask: syntheticMask()))
        let out = try #require(EditRenderer.render(doc, original: solid(width: 40, height: 30)))
        #expect(out.width == 40 && out.height == 30)
        let px = pixels(out)
        #expect(alpha(px, width: 40, x: 15, y: 10) == 255)   // the subject
        #expect(alpha(px, width: 40, x: 2, y: 2) == 0)       // outside its bounds
        #expect(alpha(px, width: 40, x: 30, y: 5) == 0)      // inside the bounds, not the subject
        // JPEG has no alpha: a removed background gets the Light background there.
        #expect(EditStorage.forOutput(doc, type: .jpeg).presentation.background == .light)
        #expect(EditStorage.forOutput(doc, type: .png).presentation.background == .none)
    }
}
