// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
@testable import KappeEditor
import Testing

private func gray(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private let email = RedactionCandidate(id: "a1b2c3d4e5f60718", label: "Email", rects: [CGRect(x: 10, y: 20, width: 120, height: 18)])
private let address = RedactionCandidate(id: "0f1e2d3c4b5a6978", label: "Address",
                                         rects: [CGRect(x: 10, y: 60, width: 150, height: 18), CGRect(x: 10, y: 80, width: 90, height: 18)])

@Suite struct RedactionSchemaTests {
    @Test func version2MigratesToVersion3() throws {
        let v2 = """
        {"schema":2,"imageWidth":400,"imageHeight":250,"scale":2,"crop":{"x":10,"y":20,"width":300,"height":200},
         "presentation":{"background":"light","padding":32},"annotations":[
          {"id":"6F1C2D3E-1111-4222-8333-944455566677","kind":"blur","start":[10,20],"end":[120,80],
           "color":"#F43F72","width":"regular","arrowStyle":"straight","strength":"strong"}]}
        """
        let doc = try EditDocument.decode(Data(v2.utf8))
        #expect(doc.schema == EditDocument.currentSchema)
        #expect(doc.dismissedRedactions.isEmpty)
        #expect(doc.crop == PixelRect(x: 10, y: 20, width: 300, height: 200))
        #expect(doc.presentation == Presentation(background: .light, padding: 32))
        #expect(doc.annotations.count == 1 && doc.annotations[0].kind == .blur && doc.annotations[0].strength == .strong)
        #expect(doc.annotations[0].redactionID == nil)
        let json = try #require(try JSONSerialization.jsonObject(with: try doc.encoded()) as? [String: Any])
        #expect(json["schema"] as? Int == EditDocument.currentSchema)
        #expect(json["dismissedRedactions"] as? [String] == [])
    }

    @Test func version3RoundTripsDismissalsSolidAndTags() throws {
        var doc = EditDocument(imageWidth: 400, imageHeight: 250, scale: 2, dismissedRedactions: ["b", "a", "b"])
        #expect(doc.dismissedRedactions == ["a", "b"])
        doc.annotations = [Annotation(kind: .solid, start: .zero, end: CGPoint(x: 40, y: 20), redactionID: "a", redactionLabel: "Key")]
        let back = try EditDocument.decode(try doc.encoded())
        #expect(back == doc)
        #expect(back.annotations[0].color == .black && back.annotations[0].strength == nil)
        // Dismissals alone are not an edit of the image.
        #expect(EditDocument(imageWidth: 1, imageHeight: 1, scale: 1, dismissedRedactions: ["a"]).isUnedited)
    }
}

@MainActor
@Suite struct RedactionReviewTests {
    private func model() -> EditorModel { EditorModel(document: EditDocument(imageWidth: 400, imageHeight: 250, scale: 2)) }

    @Test func acceptedSuggestionBecomesABlurObject() throws {
        let m = model()
        let ids = m.resolveRedactions(accept: [email], style: .blur)
        #expect(ids.count == 1)
        let blur = try #require(m.document[ids[0]])
        #expect(blur.kind == .blur && blur.strength == .strong)
        #expect(blur.rect == CGRect(x: 10, y: 20, width: 120, height: 18))
        #expect(blur.redactionID == email.id && blur.redactionLabel == "Email")
        // An ordinary object: selectable handles, movable, deletable.
        #expect(blur.handles.count == 4)
        m.selection = [blur.id]
        m.moveSelection(by: CGVector(dx: 5, dy: 5))
        #expect(m.document[blur.id]?.rect.origin == CGPoint(x: 15, y: 25))
        m.deleteSelection()
        #expect(m.document.annotations.isEmpty)
        // Deleted: the suggestion is offered again.
        #expect(m.pendingRedactions([email]) == [email])
    }

    @Test func acceptAllMakesOneObjectPerLineAndOneUndoStep() {
        let m = model()
        m.resolveRedactions(accept: [email, address], style: .pixelate)
        #expect(m.document.annotations.count == 3)
        #expect(m.document.annotations.allSatisfy { $0.kind == .pixelate && $0.strength == .strong })
        #expect(m.pendingRedactions([email, address]).isEmpty)
        m.undo()
        #expect(m.document.annotations.isEmpty)
        #expect(m.pendingRedactions([email, address]) == [email, address])
        m.redo()
        #expect(m.document.annotations.count == 3)
    }

    @Test func solidStyle() throws {
        let m = model()
        let id = try #require(m.resolveRedactions(accept: [email], style: .solid).first)
        #expect(m.document[id]?.kind == .solid && m.document[id]?.color == .black && m.document[id]?.strength == nil)
    }

    @Test func acceptingTwiceAddsNothing() {
        let m = model()
        m.resolveRedactions(accept: [email], style: .blur)
        m.resolveRedactions(accept: [email], style: .blur)
        #expect(m.document.annotations.count == 1)
    }

    @Test func dismissOneAndDismissAll() {
        let m = model()
        m.dismissRedactions([email.id])
        #expect(m.pendingRedactions([email, address]) == [address])
        m.dismissRedactions([address.id, email.id])
        #expect(m.pendingRedactions([email, address]).isEmpty)
        #expect(m.document.dismissedRedactions == [address.id, email.id].sorted())
        m.undo()
        #expect(m.pendingRedactions([email, address]) == [address])
    }

    @Test func hideCheckedDismissesTheRest() {
        let m = model()
        m.resolveRedactions(accept: [email], style: .blur, dismiss: [address.id])
        #expect(m.document.annotations.count == 1)
        #expect(m.document.dismissedRedactions == [address.id])
        m.undo()
        #expect(m.document.annotations.isEmpty && m.document.dismissedRedactions.isEmpty)
    }

    @Test func duplicateOfARedactionHidesNothing() throws {
        let m = model()
        let id = try #require(m.resolveRedactions(accept: [email], style: .blur).first)
        m.selection = [id]
        m.duplicateSelection()
        let copy = try #require(m.document.annotations.last)
        #expect(copy.id != id && copy.redactionID == nil && copy.redactionLabel == nil)
    }

    @Test func solidCoversThePixels() throws {
        var doc = EditDocument(imageWidth: 100, imageHeight: 50, scale: 1)
        doc.annotations = [Annotation(kind: .solid, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 30, y: 30))]
        let out = try #require(EditRenderer.render(doc, original: gray(width: 100, height: 50)))
        let ctx = CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 400,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: 100, height: 50))
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        #expect(data[(20 * 100 + 20) * 4] < 20)    // inside: Ink
        #expect(data[(40 * 100 + 60) * 4] > 200)   // outside: the gray image
    }
}

@Suite struct RedactionStorageTests {
    private func setup() throws -> (EditStorage, URL, UUID) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-redact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent("capture.png")
        try EditStorage.encode(gray(width: 800, height: 500), as: .png, scale: 2).write(to: file)
        return (EditStorage(base: base.appendingPathComponent("Support")), file, UUID())
    }

    /// Dismissals persist even when nothing else was edited; the image stays the original.
    @Test func dismissalsPersistWithoutEdits() throws {
        let (storage, file, id) = try setup()
        let bytes = try Data(contentsOf: file)
        var session = try storage.load(id: id, file: file, scale: 2)
        session.document.dismissRedactions(["a1b2c3d4e5f60718"])
        try storage.save(session.document, id: id, file: file, original: session.original)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(!storage.hasEdits(id: id))
        let reopened = try storage.load(id: id, file: file, scale: 2)
        #expect(reopened.document.dismissedRedactions == ["a1b2c3d4e5f60718"])
        #expect(reopened.document.isUnedited)
    }

    @Test func dismissalsPersistWithEdits() throws {
        let (storage, file, id) = try setup()
        var session = try storage.load(id: id, file: file, scale: 2)
        session.document.annotations = [Annotation(kind: .blur, start: .zero, end: CGPoint(x: 50, y: 20), redactionID: "x", redactionLabel: "Email")]
        session.document.dismissRedactions(["y"])
        try storage.save(session.document, id: id, file: file, original: session.original)
        let reopened = try storage.load(id: id, file: file, scale: 2)
        #expect(reopened.document == session.document)
        // Removing the objects again keeps the dismissals and puts the original back.
        var cleared = reopened.document
        cleared.annotations = []
        try storage.save(cleared, id: id, file: file, original: reopened.original)
        #expect(!storage.hasEdits(id: id))
        #expect(try storage.load(id: id, file: file, scale: 2).document.dismissedRedactions == ["y"])
    }
}
