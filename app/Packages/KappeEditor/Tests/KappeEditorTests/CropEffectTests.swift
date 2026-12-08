// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
@testable import KappeEditor
import Testing

/// RGBA bytes, rows top-down.
private func bytes(_ image: CGImage) -> [UInt8] {
    let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4))
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let all = bytes(image)
    let i = (y * image.width + x) * 4
    return Array(all[i..<i + 4])
}

/// Black and white columns, 2 pixels each: any blur or pixelation changes them.
private func stripes(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    for x in stride(from: 0, to: width, by: 4) { ctx.fill(CGRect(x: x, y: 0, width: 2, height: height)) }
    return ctx.makeImage()!
}

@Suite struct SchemaMigrationTests {
    @Test func version1MigratesToCurrent() throws {
        let v1 = """
        {"schema":1,"imageWidth":400,"imageHeight":250,"scale":2,"annotations":[
          {"id":"6F1C2D3E-1111-4222-8333-944455566677","kind":"arrow","start":[10,20],"end":[120,80],
           "color":"#F43F72","width":"regular","arrowStyle":"straight"}]}
        """
        let doc = try EditDocument.decode(Data(v1.utf8))
        #expect(doc.schema == EditDocument.currentSchema)
        #expect(doc.crop == nil)
        #expect(doc.presentation == Presentation(background: .none, padding: 0))
        #expect(doc.annotations.count == 1)
        #expect(doc.annotations[0].kind == .arrow && doc.annotations[0].end == CGPoint(x: 120, y: 80))
        #expect(doc.annotations[0].strength == nil)
        // Written back in the current version.
        let json = try #require(try JSONSerialization.jsonObject(with: try doc.encoded()) as? [String: Any])
        #expect(json["schema"] as? Int == EditDocument.currentSchema)
        #expect((json["presentation"] as? [String: Any])?["padding"] as? Int == 0)
    }

    @Test func version2RoundTripsCropPresentationAndEffects() throws {
        var doc = EditDocument(imageWidth: 400, imageHeight: 250, scale: 2)
        doc.crop = PixelRect(x: 455, y: 228, width: 300, height: 200)
        doc.presentation = Presentation(background: .wallpaper, padding: 64)
        doc.annotations = [Annotation(kind: .blur, start: .zero, end: CGPoint(x: 40, y: 40), strength: .strong),
                           Annotation(kind: .pixelate, start: .zero, end: CGPoint(x: 40, y: 40))]
        let back = try EditDocument.decode(try doc.encoded())
        #expect(back == doc)
        #expect(back.annotations[1].strength == .medium)
        #expect(!back.isUnedited)
        #expect(EditDocument(imageWidth: 10, imageHeight: 10, scale: 1).isUnedited)
    }
}

@Suite struct CropMathTests {
    // 1440 × 900 points at 2x, 1000 × 500 at 1x.
    let retina = PixelRect(x: 0, y: 0, width: 2880, height: 1800)
    let plain = PixelRect(x: 0, y: 0, width: 1000, height: 500)

    @Test func presetsAt1x() {
        #expect(CropMath.apply(.square, to: plain, image: plain) == PixelRect(x: 250, y: 0, width: 500, height: 500))
        #expect(CropMath.apply(.original, to: plain, image: plain) == plain)
        #expect(CropMath.apply(.free, to: PixelRect(x: 1, y: 2, width: 3, height: 4), image: plain)
                == PixelRect(x: 1, y: 2, width: 3, height: 4))
        let wide = CropMath.apply(.wide, to: plain, image: plain)
        #expect(wide.height == 500 && wide.width == 889 && wide.x == 56 && wide.y == 0)
        let standard = CropMath.apply(.standard, to: PixelRect(x: 100, y: 100, width: 200, height: 200), image: plain)
        #expect(standard == PixelRect(x: 85, y: 114, width: 231, height: 173))
    }

    @Test func presetsAt2x() {
        let wide = CropMath.apply(.wide, to: retina, image: retina)
        #expect(wide == PixelRect(x: 0, y: 90, width: 2880, height: 1620))
        let square = CropMath.apply(.square, to: retina, image: retina)
        #expect(square == PixelRect(x: 540, y: 0, width: 1800, height: 1800))
        #expect(CropMath.apply(.original, to: retina, image: retina) == retina)
    }

    @Test func exactFieldsAt2x() {
        // Editor-crop-light.png's numbers: W 1970, H 1108, X 455, Y 228.
        var r = retina
        r = CropMath.set(.width, to: 1970, of: r, ratio: nil, image: retina)
        r = CropMath.set(.height, to: 1108, of: r, ratio: nil, image: retina)
        r = CropMath.set(.x, to: 455, of: r, ratio: nil, image: retina)
        r = CropMath.set(.y, to: 228, of: r, ratio: nil, image: retina)
        #expect(r == PixelRect(x: 455, y: 228, width: 1970, height: 1108))
        var doc = EditDocument(imageWidth: 1440, imageHeight: 900, scale: 2)
        doc.crop = r
        #expect(doc.contentRect == CGRect(x: 227.5, y: 114, width: 985, height: 554))
        // Out of range: kept inside the image.
        #expect(CropMath.set(.x, to: 5000, of: r, ratio: nil, image: retina).x == 2880 - 1970)
        #expect(CropMath.set(.width, to: 9999, of: r, ratio: nil, image: retina) == PixelRect(x: 0, y: 228, width: 2880, height: 1108))
    }

    @Test func exactFieldsWithRatioAt1x() {
        let r = CropMath.set(.width, to: 400, of: plain, ratio: 4.0 / 3.0, image: plain)
        #expect(r == PixelRect(x: 0, y: 0, width: 400, height: 300))
        let tall = CropMath.set(.width, to: 900, of: plain, ratio: 1, image: plain)
        #expect(tall == PixelRect(x: 0, y: 0, width: 500, height: 500))
        let h = CropMath.set(.height, to: 90, of: plain, ratio: 16.0 / 9.0, image: plain)
        #expect(h == PixelRect(x: 0, y: 0, width: 160, height: 90))
    }

    @Test func cornerDragsKeepRatioAndStayInside() {
        let start = PixelRect(x: 0, y: 0, width: 100, height: 100)
        #expect(CropMath.move(.bottomRight, of: start, to: CGPoint(x: 300, y: 250), ratio: 1, image: plain)
                == PixelRect(x: 0, y: 0, width: 250, height: 250))
        #expect(CropMath.move(.bottomRight, of: start, to: CGPoint(x: 5000, y: 5000), ratio: nil, image: plain)
                == PixelRect(x: 0, y: 0, width: 1000, height: 500))
        // Past the opposite corner the rectangle flips; never smaller than the minimum.
        let flipped = CropMath.move(.bottomRight, of: PixelRect(x: 100, y: 100, width: 50, height: 50), to: CGPoint(x: 99, y: 99),
                                    ratio: nil, image: plain)
        #expect(flipped == PixelRect(x: 92, y: 92, width: 8, height: 8))
        #expect(CropMath.offset(start, dx: -10, dy: 1000, image: plain) == PixelRect(x: 0, y: 400, width: 100, height: 100))
    }
}

@Suite struct CropRenderTests {
    @Test func outputSizeIsCropPlusPaddingAt2x() throws {
        var doc = EditDocument(imageWidth: 400, imageHeight: 250, scale: 2)
        doc.crop = PixelRect(x: 100, y: 50, width: 300, height: 200)
        doc.presentation = Presentation(background: .light, padding: 32)
        let out = try #require(EditRenderer.render(doc, original: stripes(width: 800, height: 500)))
        #expect(out.width == 300 + 2 * 64 && out.height == 200 + 2 * 64)
        #expect(EditRenderer.outputPixelSize(doc) == CGSize(width: out.width, height: out.height))
        // Padding is the Light background (FAF8F7).
        #expect(pixel(out, 5, 5) == [0xFA, 0xF8, 0xF7, 255])
        // The image starts after the padding with the crop's first pixel: pixel 100 is black (100 mod 4 = 0).
        #expect(pixel(out, 64, 64)[0] == 0)
        #expect(pixel(out, 66, 64)[0] == 255)
    }

    @Test func outputSizeIsCropPlusPaddingAt1x() throws {
        var doc = EditDocument(imageWidth: 400, imageHeight: 250, scale: 1)
        doc.crop = PixelRect(x: 10, y: 10, width: 200, height: 100)
        doc.presentation = Presentation(background: .none, padding: 64)
        let out = try #require(EditRenderer.render(doc, original: stripes(width: 400, height: 250)))
        #expect(out.width == 328 && out.height == 228)
        #expect(pixel(out, 2, 2)[3] == 0)   // transparent padding without a background
        doc.presentation.padding = 0
        let plain = try #require(EditRenderer.render(doc, original: stripes(width: 400, height: 250)))
        #expect(plain.width == 200 && plain.height == 100)
    }

    @Test func objectsOutsideTheCropAreIgnored() throws {
        let original = stripes(width: 200, height: 200)
        var doc = EditDocument(imageWidth: 200, imageHeight: 200, scale: 1)
        doc.crop = PixelRect(x: 0, y: 0, width: 100, height: 100)
        let bare = try #require(EditRenderer.render(doc, original: original))
        doc.annotations = [Annotation(kind: .highlighter, start: CGPoint(x: 150, y: 150), end: CGPoint(x: 190, y: 190), color: .blue),
                           Annotation(kind: .blur, start: CGPoint(x: 120, y: 0), end: CGPoint(x: 190, y: 90))]
        let outside = try #require(EditRenderer.render(doc, original: original))
        #expect(bytes(outside) == bytes(bare))
        #expect(doc.annotations.count == 2)   // still in the document
        doc.annotations.append(Annotation(kind: .highlighter, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 40, y: 40), color: .blue))
        let inside = try #require(EditRenderer.render(doc, original: original))
        #expect(bytes(inside) != bytes(bare))
    }

    @Test func blurIsBakedIntoTheOutput() throws {
        let original = stripes(width: 400, height: 200)
        var doc = EditDocument(imageWidth: 200, imageHeight: 100, scale: 2)
        doc.annotations = [Annotation(kind: .blur, start: CGPoint(x: 50, y: 20), end: CGPoint(x: 150, y: 80), strength: .light)]
        let out = try #require(EditRenderer.render(doc, original: original))
        let before = bytes(original), after = bytes(out)
        func value(_ b: [UInt8], _ x: Int, _ y: Int) -> UInt8 { b[(y * 400 + x) * 4] }
        // Under the blur: the stripes are gone (mid greys instead of pure black and white).
        var changed = 0
        for x in 120..<280 where value(after, x, 100) != value(before, x, 100) { changed += 1 }
        #expect(changed > 150)
        #expect((120..<280).allSatisfy { value(after, $0, 100) > 40 && value(after, $0, 100) < 215 })
        // Outside it: untouched.
        #expect((0..<80).allSatisfy { value(after, $0, 100) == value(before, $0, 100) })
        #expect((120..<280).allSatisfy { value(after, $0, 10) == value(before, $0, 10) })
    }

    @Test func pixelateMakesEvenCells() throws {
        let original = stripes(width: 200, height: 100)
        var doc = EditDocument(imageWidth: 200, imageHeight: 100, scale: 1)
        doc.annotations = [Annotation(kind: .pixelate, start: CGPoint(x: 20, y: 20), end: CGPoint(x: 80, y: 60), strength: .medium)]
        let out = try #require(EditRenderer.render(doc, original: original))
        let after = bytes(out), before = bytes(original)
        func value(_ b: [UInt8], _ x: Int, _ y: Int) -> UInt8 { b[(y * 200 + x) * 4] }
        // One 10-pixel cell from (20, 20): a single value, where the original alternates.
        let cell = (20..<30).map { value(after, $0, 25) }
        #expect(Set(cell).count == 1)
        #expect(Set((20..<30).map { value(before, $0, 25) }).count == 2)
        #expect(value(after, 10, 25) == value(before, 10, 25))
    }
}

@Suite struct CropStorageTests {
    @Test func cropOnlySaveChangesTheFileAndRevertRestoresIt() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-crop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent("shot.png")
        try EditStorage.encode(stripes(width: 800, height: 500), as: .png, scale: 2).write(to: file)
        let before = try Data(contentsOf: file)
        let storage = EditStorage(base: base.appendingPathComponent("Support"))
        let id = UUID()
        var session = try storage.load(id: id, file: file, scale: 2)
        session.document.crop = PixelRect(x: 100, y: 100, width: 400, height: 200)
        session.document.presentation = Presentation(background: .dark, padding: 32)
        let saved = try storage.save(session.document, id: id, file: file, original: session.original)
        #expect(saved.pixelWidth == 400 + 128 && saved.pixelHeight == 200 + 128)
        let reopened = try storage.load(id: id, file: file, scale: 2)
        #expect(reopened.document == session.document)
        #expect(reopened.original.width == 800)   // editing starts from the whole original again
        try storage.revert(id: id, file: file)
        #expect(try Data(contentsOf: file) == before)
    }
}

@MainActor @Suite struct CropModelTests {
    @Test func cropModeAppliesCancelsAndRemoves() {
        let model = EditorModel(document: EditDocument(imageWidth: 500, imageHeight: 250, scale: 2))
        model.tool = .arrow
        model.tool = .crop
        #expect(model.cropDraft == PixelRect(x: 0, y: 0, width: 1000, height: 500))
        model.setCropAspect(.square)
        #expect(model.cropDraft == PixelRect(x: 250, y: 0, width: 500, height: 500))
        model.cancelCrop()
        #expect(model.cropDraft == nil && model.document.crop == nil && model.tool == .arrow)

        model.tool = .crop
        model.setCropField(.width, 600)
        model.setCropField(.x, 100)
        model.applyCrop()
        #expect(model.document.crop == PixelRect(x: 100, y: 0, width: 600, height: 500))
        #expect(model.tool == .arrow)
        model.undo()
        #expect(model.document.crop == nil)
        model.redo()
        // Changed later: Reset and Apply removes it.
        model.tool = .crop
        #expect(model.cropDraft == PixelRect(x: 100, y: 0, width: 600, height: 500))
        model.resetCrop()
        model.applyCrop()
        #expect(model.document.crop == nil)
    }

    @Test func effectsAreObjectsLikeAnyOther() {
        let model = EditorModel(document: EditDocument(imageWidth: 400, imageHeight: 250, scale: 1))
        model.tool = .pixelate
        let id = model.create(at: CGPoint(x: 10, y: 10))!
        model.drag(id, to: CGPoint(x: 80, y: 60), constrain: false)
        model.finishCreate(id)
        #expect(model.document[id]?.kind == .pixelate && model.document[id]?.strength == .medium)
        model.setStrength(.strong)
        #expect(model.document[id]?.strength == .strong)
        model.selection = [id]
        model.move(.bottomRight, of: id, to: CGPoint(x: 100, y: 100), constrain: false)
        #expect(model.document[id]?.rect == CGRect(x: 10, y: 10, width: 90, height: 90))
        model.deleteSelection()
        #expect(model.document.annotations.isEmpty)
        model.undo()
        #expect(model.document[id] != nil)
    }

    @Test func backgroundSwitchRemembersTheLastChoice() {
        let model = EditorModel(document: EditDocument(imageWidth: 100, imageHeight: 100, scale: 1))
        model.setBackgroundEnabled(true)
        #expect(model.document.presentation.background == .light)
        model.setBackground(.dark)
        model.setBackgroundEnabled(false)
        #expect(model.document.presentation.background == .none)
        model.setBackgroundEnabled(true)
        #expect(model.document.presentation.background == .dark)
        model.setPadding(64)
        #expect(model.document.presentation.padding == 64)
    }
}
