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

/// An opaque image: red (255, 51, 51) above row `split`, blue (51, 51, 255) from it down.
private func twoTone(width: Int, height: Int, split: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1))
    // Core Graphics is y-up: the top rows are the highest.
    ctx.fill(CGRect(x: 0, y: height - split, width: width, height: split))
    return ctx.makeImage()!
}

private func rgba(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> [UInt8] {
    let i = (y * width + x) * 4
    return Array(bytes[i..<i + 4])
}

private let red: [UInt8] = [255, 51, 51, 255], blue: [UInt8] = [51, 51, 255, 255], white: [UInt8] = [255, 255, 255, 255]

@Suite struct LiftSchemaTests {
    @Test func version3MigratesToVersion5WithoutALift() throws {
        let v3 = """
        {"schema":3,"imageWidth":400,"imageHeight":250,"scale":2,"crop":{"x":10,"y":20,"width":300,"height":200},
         "presentation":{"background":"light","padding":32},"dismissedRedactions":["a1b2c3d4e5f60718"],"annotations":[
          {"id":"6F1C2D3E-1111-4222-8333-944455566677","kind":"solid","start":[10,20],"end":[120,80],
           "color":"#0B0B0B","width":"regular","arrowStyle":"straight","redactionID":"a1b2c3d4e5f60718","redactionLabel":"Email"}]}
        """
        let doc = try EditDocument.decode(Data(v3.utf8))
        #expect(doc.schema == 5)
        #expect(doc.lift == nil)
        #expect(doc.dismissedRedactions == ["a1b2c3d4e5f60718"])
        #expect(doc.crop == PixelRect(x: 10, y: 20, width: 300, height: 200))
        #expect(doc.annotations.count == 1 && doc.annotations[0].kind == .solid && doc.annotations[0].redactionLabel == "Email")
    }

    @Test func version4CutoutBecomesALiftOnNone() throws {
        let stored = try #require(CutoutMask(fullMask: syntheticMask()))
        let mask = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(stored))
        let v4: [String: Any] = ["schema": 4, "imageWidth": 40, "imageHeight": 30, "scale": 1, "annotations": [],
                                 "presentation": ["background": "none", "padding": 0], "dismissedRedactions": [], "cutout": mask]
        let doc = try EditDocument.decode(try JSONSerialization.data(withJSONObject: v4))
        #expect(doc.schema == 5)
        let lift = try #require(doc.lift)
        #expect(lift.mask == stored)
        #expect(lift.background == .colour(nil))
        #expect(lift.offset == .zero && lift.scale == 1 && lift.behindCount == 0)
        #expect(!doc.isUnedited)
        // Saved as schema 5: a lift, no cutout.
        let json = try #require(try JSONSerialization.jsonObject(with: try doc.encoded()) as? [String: Any])
        #expect(json["schema"] as? Int == 5)
        #expect(json["cutout"] == nil)
        #expect(json["lift"] != nil)
    }

    @Test func version5RoundTripsEveryBackground() throws {
        let stored = try #require(CutoutMask(fullMask: syntheticMask()))
        for background in [LiftBackground.original, .blur(amount: 60), .colour(nil), .colour(.sand)] {
            var doc = EditDocument(imageWidth: 20, imageHeight: 15, scale: 2)
            #expect(doc.isUnedited)
            doc.lift = SubjectLift(mask: stored, offset: CGPoint(x: 4, y: -2), scale: 1.5, background: background)
            #expect(!doc.isUnedited)
            let back = try EditDocument.decode(try doc.encoded())
            #expect(back == doc)
            #expect(back.lift?.mask.alphaMask == syntheticMask().cropped(to: stored.bounds))
        }
    }

    @Test func valuesAreClamped() throws {
        let stored = try #require(CutoutMask(fullMask: syntheticMask()))
        var lift = SubjectLift(mask: stored, scale: 20, background: .blur(amount: 140), behindCount: -3)
        #expect(lift.scale == 8 && lift.background == .blur(amount: 100) && lift.behindCount == 0)
        lift.scale = 0.01
        #expect(lift.scale == 0.1)
        #expect(LiftBackground.blur(amount: 100).blurPoints == 40)
        #expect(LiftColour.allCases.map(\.hex) == [0xFFFFFF, 0xEADBC8, 0xF2C1DD, 0x1C1C1E])
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1,
                               annotations: [Annotation(kind: .arrow, start: .zero, end: CGPoint(x: 9, y: 9))])
        doc.lift = SubjectLift(mask: stored, behindCount: 5)
        #expect(doc.behindCount == 1)
    }
}

@Suite struct LiftRenderTests {
    /// A highlighter over the subject: behind it, the subject's pixel shows plain; in front, it is tinted.
    @Test func annotationsBehindAndInFrontOfTheSubject() throws {
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        doc.annotations = [Annotation(kind: .highlighter, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 40, y: 30), color: .blue)]
        let mask = try #require(CutoutMask(fullMask: syntheticMask()))
        doc.lift = SubjectLift(mask: mask, background: .colour(.white), behindCount: 1)
        var px = pixels(try #require(EditRenderer.render(doc, original: solid(width: 40, height: 30))))
        #expect(rgba(px, width: 40, x: 15, y: 10) == red)        // the subject, over the highlighter
        #expect(rgba(px, width: 40, x: 2, y: 2) != white)        // the highlighter on the white background
        doc.lift?.behindCount = 0
        px = pixels(try #require(EditRenderer.render(doc, original: solid(width: 40, height: 30))))
        #expect(rgba(px, width: 40, x: 15, y: 10) != red)        // tinted: the highlighter is in front
    }

    @Test func noneIsTransparentAndColourMoves() throws {
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        let mask = try #require(CutoutMask(fullMask: syntheticMask()))
        doc.lift = SubjectLift(mask: mask, offset: CGPoint(x: 0, y: 10), background: .colour(nil))
        let px = pixels(try #require(EditRenderer.render(doc, original: twoTone(width: 40, height: 30, split: 10))))
        #expect(alpha(px, width: 40, x: 2, y: 2) == 0)            // None: transparent
        #expect(alpha(px, width: 40, x: 15, y: 7) == 0)           // the subject left its place
        #expect(rgba(px, width: 40, x: 15, y: 17) == red)         // original row 7, moved down 10
        #expect(rgba(px, width: 40, x: 15, y: 22) == blue)        // original row 12
        // A PNG stays transparent; a JPEG gets Light.
        #expect(EditStorage.forOutput(doc, type: .png).presentation.background == .none)
        #expect(EditStorage.forOutput(doc, type: .jpeg).presentation.background == .light)
        doc.lift?.background = .colour(.ink)
        #expect(EditStorage.forOutput(doc, type: .jpeg).presentation.background == .none)
    }

    /// With Blur (and Original) the subject stays where it was in the screenshot, whatever offset and scale say.
    @Test func blurIgnoresOffsetAndScale() throws {
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        let mask = try #require(CutoutMask(fullMask: syntheticMask()))
        doc.lift = SubjectLift(mask: mask, offset: CGPoint(x: 0, y: 10), scale: 3, background: .blur(amount: 100))
        let original = twoTone(width: 40, height: 30, split: 10)
        let px = pixels(try #require(EditRenderer.render(doc, original: original)))
        #expect(rgba(px, width: 40, x: 15, y: 7) == red)          // sharp, in place
        #expect(rgba(px, width: 40, x: 15, y: 12) == blue)
        #expect(rgba(px, width: 40, x: 2, y: 2) != red)           // the blurred background mixes the two
        #expect(alpha(px, width: 40, x: 2, y: 2) == 255)
        doc.lift?.background = .original
        let plain = pixels(try #require(EditRenderer.render(doc, original: original)))
        #expect(plain == pixels(try #require(EditRenderer.render(EditDocument(imageWidth: 40, imageHeight: 30, scale: 1), original: original))))
        #expect(doc.lift?.offset == CGPoint(x: 0, y: 10) && doc.lift?.scale == 3)   // kept for Colour
    }

    @Test func deletingAndArrangingKeepTheSides() throws {
        let mask = try #require(CutoutMask(fullMask: syntheticMask()))
        let a = Annotation(kind: .arrow, start: .zero, end: CGPoint(x: 9, y: 9))
        let b = Annotation(kind: .line, start: .zero, end: CGPoint(x: 9, y: 9))
        let c = Annotation(kind: .rectangle, start: .zero, end: CGPoint(x: 9, y: 9))
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1, annotations: [a, b, c])
        doc.lift = SubjectLift(mask: mask, behindCount: 2)   // a and b behind, c in front
        doc.arrange([a.id], .front)
        #expect(doc.annotations.map(\.id) == [b.id, c.id, a.id] && doc.behindCount == 1)
        doc.arrange([c.id], .back)
        #expect(doc.annotations.map(\.id) == [c.id, b.id, a.id] && doc.behindCount == 2)
        doc.delete([c.id])
        #expect(doc.annotations.map(\.id) == [b.id, a.id] && doc.behindCount == 1)
    }
}

@MainActor
@Suite struct LiftModelTests {
    private func model() throws -> (EditorModel, SubjectLift) {
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        doc.annotations = [Annotation(kind: .arrow, start: .zero, end: CGPoint(x: 9, y: 9))]
        return (EditorModel(document: doc), SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask()))))
    }

    /// Each call is one undo step: undo brings back the document before it, redo the one after.
    private func expectOneStep(_ model: EditorModel, _ body: () -> Void) {
        let before = model.document
        body()
        let after = model.document
        #expect(after != before)
        model.undo()
        #expect(model.document == before)
        model.redo()
        #expect(model.document == after)
    }

    @Test func everyCallIsOneUndoStep() throws {
        let (model, lift) = try model()
        expectOneStep(model) { model.setLift(lift) }
        expectOneStep(model) { model.moveLift(by: CGVector(dx: 5, dy: -3)) }
        #expect(model.document.lift?.offset == CGPoint(x: 5, y: -3))
        expectOneStep(model) { model.scaleLift(to: 2) }
        expectOneStep(model) { model.setBehindCount(1) }
        expectOneStep(model) { model.setLiftBackground(.blur(amount: 30)) }
        expectOneStep(model) { model.removeLift() }
        #expect(model.document.lift == nil)
    }

    @Test func movingNeedsAColourBackground() throws {
        let (model, lift) = try model()
        model.setLift(SubjectLift(mask: lift.mask, background: .original))
        let steps = model.document
        model.moveLift(by: CGVector(dx: 5, dy: 5))
        model.scaleLift(to: 2)
        #expect(model.document == steps)
        model.setLiftBackground(.colour(.blush))
        model.scaleLift(to: 100)
        #expect(model.document.lift?.scale == 8)
        model.setBehindCount(9)
        #expect(model.document.lift?.behindCount == 1)
    }
}

@Suite struct LayersTests {
    private func document() throws -> (EditDocument, Annotation, Annotation, Annotation) {
        let text = Annotation(kind: .text, start: CGPoint(x: 2, y: 2), end: CGPoint(x: 2, y: 2), text: "Halde\nvase")
        let blur = Annotation(kind: .blur, start: .zero, end: CGPoint(x: 10, y: 10))
        let arrow = Annotation(kind: .arrow, start: CGPoint(x: 0, y: 25), end: CGPoint(x: 8, y: 28), color: .blue)
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1, annotations: [text, blur, arrow])
        doc.lift = SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask())), background: .blur(amount: 60),
                               behindCount: 1)
        return (doc, text, blur, arrow)
    }

    @Test func rowsRunFrontToBack() throws {
        let (doc, text, _, arrow) = try document()
        let rows = LayerList.rows(doc)
        #expect(rows.map(\.name) == ["Arrow", "Subject", "Halde", "Background"])   // no blur row
        #expect(rows.map(\.detail) == ["Blue", "21 × 10", "Text", "Blurred"])
        #expect(rows[0].kind == .object(arrow.id, .arrow) && rows[2].kind == .object(text.id, .text))
        var none = doc
        none.lift?.background = .colour(nil)
        #expect(LayerList.rows(none).last?.detail == "None")
        none.lift?.background = .colour(.blush)
        #expect(LayerList.rows(none).last?.detail == "Blush")
        #expect(LayerList.rows(EditDocument(imageWidth: 4, imageHeight: 4, scale: 1)).isEmpty)
    }

    @Test func hiddenDecodesAsFalseAndRoundTrips() throws {
        let old = """
        {"id":"6F1C2D3E-1111-4222-8333-944455566677","kind":"arrow","start":[1,2],"end":[3,4],"color":"#F43F72",
         "width":"regular","arrowStyle":"straight"}
        """
        let a = try JSONDecoder().decode(Annotation.self, from: Data(old.utf8))
        #expect(!a.hidden)
        let plain = try #require(String(data: try JSONEncoder().encode(a), encoding: .utf8))
        #expect(!plain.contains("hidden"))
        var (doc, _, _, _) = try document()
        doc.annotations[0].hidden = true
        doc.lift?.subjectHidden = true
        doc.lift?.backgroundHidden = true
        let back = try EditDocument.decode(try doc.encoded())
        #expect(back == doc)
        let lift = try JSONDecoder().decode(SubjectLift.self, from: Data(#"{"mask":\#(String(data: try JSONEncoder().encode(doc.lift!.mask), encoding: .utf8)!)}"#.utf8))
        #expect(!lift.subjectHidden && !lift.backgroundHidden && lift.background == .colour(nil))
    }

    @Test func hiddenLayersAreNotRendered() throws {
        let mask = try #require(CutoutMask(fullMask: syntheticMask()))
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        doc.annotations = [Annotation(kind: .highlighter, start: .zero, end: CGPoint(x: 40, y: 30), color: .blue)]
        doc.lift = SubjectLift(mask: mask, background: .colour(.white))
        let original = solid(width: 40, height: 30)
        var px = pixels(try #require(EditRenderer.render(doc, original: original)))
        #expect(rgba(px, width: 40, x: 2, y: 2) != white)        // the highlighter, in front
        doc.annotations[0].hidden = true
        doc.lift?.subjectHidden = true
        px = pixels(try #require(EditRenderer.render(doc, original: original)))
        #expect(rgba(px, width: 40, x: 2, y: 2) == white)        // highlighter hidden
        #expect(rgba(px, width: 40, x: 15, y: 10) == white)      // subject hidden
        doc.lift?.backgroundHidden = true
        px = pixels(try #require(EditRenderer.render(doc, original: original)))
        #expect(alpha(px, width: 40, x: 2, y: 2) == 0)           // nothing at all
    }

    @Test func subjectImageIsTheSubjectAlone() throws {
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1)
        doc.lift = SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask())), offset: CGPoint(x: 5, y: 5), scale: 2)
        let image = try #require(EditRenderer.subjectImage(doc, original: twoTone(width: 40, height: 30, split: 10)))
        #expect(image.width == 21 && image.height == 10)         // the bounds: x 10…30, y 5…14, not moved or scaled
        let px = pixels(image)
        #expect(rgba(px, width: 21, x: 0, y: 0) == red)          // original row 5
        #expect(rgba(px, width: 21, x: 0, y: 9) == blue)         // original row 14
        #expect(alpha(px, width: 21, x: 20, y: 0) == 0)          // the soft edge column, outside the subject here
    }
}

@MainActor
@Suite struct LayersModelTests {
    private func model() throws -> (EditorModel, UUID) {
        let arrow = Annotation(kind: .arrow, start: CGPoint(x: 0, y: 25), end: CGPoint(x: 8, y: 28))
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1, annotations: [arrow])
        doc.lift = SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask())), background: .original)
        let model = EditorModel(document: doc)
        model.tool = .select
        return (model, arrow.id)
    }

    @Test func clickingHitsFrontToBack() throws {
        let (model, arrow) = try model()
        #expect(model.hitLayer(CGPoint(x: 15, y: 10), tolerance: 2) == .subject)
        #expect(model.hitLayer(CGPoint(x: 2, y: 2), tolerance: 2) == nil)            // not the subject's pixels
        #expect(model.hitLayer(CGPoint(x: 4, y: 26.5), tolerance: 2) == .object(arrow))
        model.setSubjectHidden(true)
        #expect(model.hitLayer(CGPoint(x: 15, y: 10), tolerance: 2) == nil)
        model.setSubjectHidden(false)
        // Moved with a Colour background: hit where it is drawn.
        model.setLiftBackground(.colour(nil))
        model.moveLift(by: CGVector(dx: 0, dy: 10))
        #expect(model.hitLayer(CGPoint(x: 15, y: 6), tolerance: 2) == nil)
        #expect(model.hitLayer(CGPoint(x: 15, y: 16), tolerance: 2) == .subject)
    }

    @Test func subjectSelection() throws {
        let (model, arrow) = try model()
        model.selectSubject()
        #expect(model.subjectSelected && model.selection.isEmpty)
        model.selection = [arrow]
        #expect(!model.subjectSelected)
        model.selectSubject()
        model.tool = .arrow
        #expect(!model.subjectSelected)
        model.tool = .select
        model.selectSubject()
        model.removeLift()
        #expect(!model.subjectSelected)
        model.undo()                 // the lift is back, nothing selected
        #expect(model.document.lift != nil && !model.subjectSelected)
        model.selectSubject()
        model.redo()                 // removed again: the subject cannot stay selected
        #expect(model.document.lift == nil && !model.subjectSelected)
        model.selectSubject()
        #expect(!model.subjectSelected)
    }

    @Test func eyesAreUndoSteps() throws {
        let (model, arrow) = try model()
        model.setHidden(arrow, true)
        #expect(model.document[arrow]?.hidden == true)
        model.setSubjectHidden(true)
        model.setBackgroundHidden(true)
        #expect(model.document.lift?.subjectHidden == true && model.document.lift?.backgroundHidden == true)
        model.undo(); model.undo(); model.undo()
        #expect(model.document[arrow]?.hidden == false && model.document.lift?.subjectHidden == false
            && model.document.lift?.backgroundHidden == false)
    }

    @Test func backgroundKindsRememberTheirValues() throws {
        let (model, _) = try model()
        model.setLiftBackgroundKind(.colour)
        #expect(model.document.lift?.background == .colour(nil))     // the first switch picks None
        model.setLiftBackground(.colour(.sand))
        model.setLiftBackgroundKind(.blur)
        #expect(model.document.lift?.background == .blur(amount: 60))
        // A slider drag is one undo step.
        let before = model.document
        model.beginGesture()
        model.setLiftBlur(20, live: true)
        model.setLiftBlur(35, live: true)
        model.endGesture()
        #expect(model.document.lift?.background == .blur(amount: 35))
        model.undo()
        #expect(model.document == before)
        model.redo()
        model.setLiftBackgroundKind(.colour)
        #expect(model.document.lift?.background == .colour(.sand))
        model.setLiftBackgroundKind(.blur)
        #expect(model.document.lift?.background == .blur(amount: 35))
    }
}

@Suite struct LiftEditingTests {
    private func lift() throws -> SubjectLift {
        SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask())), background: .colour(nil))
    }

    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 0.001 && abs(a.y - b.y) < 0.001 }

    @Test func cornersScaleAroundTheOppositeCorner() throws {
        let start = try lift()
        let box = start.placedBounds(scale: 1)
        // Drag the bottom-right corner outward along the diagonal by the box's own size: twice as big.
        let next = start.resized(.bottomRight, by: CGVector(dx: box.width, dy: box.height), scale: 1)
        #expect(abs(next.scale - 2) < 0.001)
        let placed = next.placedBounds(scale: 1)
        #expect(near(CGPoint(x: placed.minX, y: placed.minY), CGPoint(x: box.minX, y: box.minY)))
        #expect(abs(placed.width - box.width * 2) < 0.001)
        // The top-left corner inward: the bottom-right stays put.
        let smaller = start.resized(.topLeft, by: CGVector(dx: box.width / 2, dy: box.height / 2), scale: 1)
        #expect(abs(smaller.scale - 0.5) < 0.001)
        let s = smaller.placedBounds(scale: 1)
        #expect(near(CGPoint(x: s.maxX, y: s.maxY), CGPoint(x: box.maxX, y: box.maxY)))
    }

    @Test func edgesScaleAroundTheOppositeEdgesMidpoint() throws {
        let start = try lift()
        let box = start.placedBounds(scale: 1)
        let next = start.resized(.right, by: CGVector(dx: box.width, dy: 50), scale: 1)   // the y movement is ignored
        #expect(abs(next.scale - 2) < 0.001)
        let placed = next.placedBounds(scale: 1)
        #expect(near(CGPoint(x: placed.minX, y: placed.midY), CGPoint(x: box.minX, y: box.midY)))
        let up = start.resized(.top, by: CGVector(dx: 0, dy: -box.height), scale: 1)
        let u = up.placedBounds(scale: 1)
        #expect(near(CGPoint(x: u.midX, y: u.maxY), CGPoint(x: box.midX, y: box.maxY)))
    }

    @Test func resizingIsClamped() throws {
        let start = try lift()
        let box = start.placedBounds(scale: 1)
        let tiny = start.resized(.bottomRight, by: CGVector(dx: -box.width * 5, dy: -box.height * 5), scale: 1)
        #expect(tiny.scale == 0.1)
        let t = tiny.placedBounds(scale: 1)
        #expect(near(CGPoint(x: t.minX, y: t.minY), CGPoint(x: box.minX, y: box.minY)))
        let huge = start.resized(.left, by: CGVector(dx: -box.width * 20, dy: 0), scale: 1)
        #expect(huge.scale == 8)
    }

    @Test func handlesAreFoundNearTheirPoints() throws {
        let start = try lift()
        let points = start.handlePoints(scale: 1, outset: 2)
        let corner = try #require(points[.topRight])
        #expect(start.handle(at: CGPoint(x: corner.x + 1, y: corner.y - 1), scale: 1, outset: 2, tolerance: 4) == .topRight)
        #expect(start.handle(at: CGPoint(x: 0, y: 0), scale: 1, outset: 2, tolerance: 4) == nil)
    }
}

@Suite struct LayerReorderTests {
    /// Front to back: arrow, Subject, text, Background; the blur area is an effect and not listed.
    private func document() throws -> (EditDocument, Annotation, Annotation, Annotation) {
        let text = Annotation(kind: .text, start: CGPoint(x: 2, y: 2), end: CGPoint(x: 2, y: 2), text: "Halde")
        let blur = Annotation(kind: .blur, start: .zero, end: CGPoint(x: 10, y: 10))
        let arrow = Annotation(kind: .arrow, start: CGPoint(x: 0, y: 25), end: CGPoint(x: 8, y: 28))
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1, annotations: [blur, text, arrow])
        doc.lift = SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask())), background: .colour(nil),
                               behindCount: 2)
        return (doc, text, blur, arrow)
    }

    @Test func frontToBehind() throws {
        let (doc, text, blur, arrow) = try document()
        let moved = LayerList.move(arrow.id, toGap: 3, in: doc)   // just above Background
        #expect(LayerList.rows(moved).map(\.name) == ["Subject", "Halde", "Arrow", "Background"])
        #expect(moved.annotations.map(\.id) == [blur.id, arrow.id, text.id])
        #expect(moved.lift?.behindCount == 3)
    }

    @Test func behindToFront() throws {
        let (doc, text, blur, arrow) = try document()
        let moved = LayerList.move(text.id, toGap: 0, in: doc)
        #expect(LayerList.rows(moved).map(\.name) == ["Halde", "Arrow", "Subject", "Background"])
        #expect(moved.annotations.map(\.id) == [blur.id, arrow.id, text.id])
        #expect(moved.lift?.behindCount == 1)
    }

    @Test func nothingGoesBelowBackgroundAndNoOpsChangeNothing() throws {
        let (doc, text, _, arrow) = try document()
        let low = LayerList.move(arrow.id, toGap: 99, in: doc)
        #expect(LayerList.rows(low).last?.name == "Background")
        #expect(LayerList.rows(low).map(\.name) == ["Subject", "Halde", "Arrow", "Background"])
        #expect(LayerList.move(arrow.id, toGap: 0, in: doc) == doc)
        #expect(LayerList.move(arrow.id, toGap: 1, in: doc) == doc)
        #expect(LayerList.move(text.id, toGap: 3, in: doc) == doc)
    }
}

@MainActor
@Suite struct LiftEditingModelTests {
    private func model(_ background: LiftBackground = .colour(nil)) throws -> EditorModel {
        let arrow = Annotation(kind: .arrow, start: CGPoint(x: 0, y: 25), end: CGPoint(x: 8, y: 28))
        var doc = EditDocument(imageWidth: 40, imageHeight: 30, scale: 1, annotations: [arrow])
        doc.lift = SubjectLift(mask: try #require(CutoutMask(fullMask: syntheticMask())), background: background)
        return EditorModel(document: doc)
    }

    @Test func aDragIsOneUndoStep() throws {
        let model = try model()
        let before = model.document
        let start = try #require(model.document.lift)
        model.beginGesture()
        for dx in 1...5 {
            var next = start
            next.offset = CGPoint(x: CGFloat(dx), y: 0)
            model.setLiftPlacement(next)
        }
        model.setLiftPlacement(start.resized(.bottomRight, by: CGVector(dx: 20, dy: 10), scale: 1))
        model.endGesture()
        #expect(model.document != before)
        model.undo()
        #expect(model.document == before)
    }

    @Test func placementNeedsAColourBackground() throws {
        for background in [LiftBackground.original, .blur(amount: 60)] {
            let model = try model(background)
            let before = model.document
            var moved = try #require(model.document.lift)
            moved.offset = CGPoint(x: 9, y: 9)
            moved.scale = 2
            model.setLiftPlacement(moved)
            model.nudgeLift(by: CGVector(dx: 1, dy: 0))
            #expect(model.document == before)
        }
    }

    @Test func nudgesWithinASecondMerge() throws {
        let model = try model()
        let before = model.document
        let t = Date(timeIntervalSinceReferenceDate: 1000)
        model.nudgeLift(by: CGVector(dx: 1, dy: 0), now: t)
        model.nudgeLift(by: CGVector(dx: 10, dy: 0), now: t.addingTimeInterval(0.5))
        model.nudgeLift(by: CGVector(dx: 0, dy: 1), now: t.addingTimeInterval(1.2))   // 0.7 s after the last
        #expect(model.document.lift?.offset == CGPoint(x: 11, y: 1))
        model.undo()
        #expect(model.document == before)

        // More than a second apart: separate steps.
        model.nudgeLift(by: CGVector(dx: 1, dy: 0), now: t.addingTimeInterval(10))
        model.nudgeLift(by: CGVector(dx: 1, dy: 0), now: t.addingTimeInterval(11.5))
        model.undo()
        #expect(model.document.lift?.offset == CGPoint(x: 1, y: 0))
        model.undo()
        #expect(model.document == before)

        // Another change in between: separate steps too.
        model.nudgeLift(by: CGVector(dx: 1, dy: 0), now: t.addingTimeInterval(20))
        model.setHidden(try #require(model.document.annotations.first?.id), true)
        model.nudgeLift(by: CGVector(dx: 1, dy: 0), now: t.addingTimeInterval(20.2))
        model.undo()
        #expect(model.document.lift?.offset == CGPoint(x: 1, y: 0))
    }

    @Test func aDropIsOneUndoStep() throws {
        let model = try model()
        let arrow = try #require(model.document.annotations.first?.id)
        let before = model.document
        model.moveLayer(arrow, toGap: 2)                 // behind the subject
        #expect(model.document.lift?.behindCount == 1)
        model.undo()
        #expect(model.document == before)
        model.moveLayer(arrow, toGap: 0)                 // already there: no step
        #expect(!model.canUndo || model.document == before)
    }

    @Test func deletingTheSubjectPutsItBack() throws {
        let model = try model()
        model.selectSubject()
        let before = model.document
        model.removeLift()
        #expect(model.document.lift == nil)
        model.undo()
        #expect(model.document == before)
    }
}
