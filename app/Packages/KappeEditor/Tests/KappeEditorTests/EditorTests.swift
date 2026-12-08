// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import KappeCore
@testable import KappeEditor
import Testing
import UniformTypeIdentifiers

private func image(width: Int, height: Int, gray: CGFloat = 0.9) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func sampleDocument(scale: Double = 2) -> EditDocument {
    var doc = EditDocument(imageWidth: 400, imageHeight: 250, scale: scale)
    doc.annotations = [
        Annotation(kind: .arrow, start: CGPoint(x: 10, y: 20), end: CGPoint(x: 120, y: 80)),
        Annotation(kind: .arrow, start: CGPoint(x: 10, y: 20), end: CGPoint(x: 120, y: 80), control: CGPoint(x: 30, y: 90),
                   color: .blue, width: .bold, arrowStyle: .curved),
        Annotation(kind: .line, start: .zero, end: CGPoint(x: 50, y: 50), color: .black, width: .thin),
        Annotation(kind: .rectangle, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 200, y: 160)),
        Annotation(kind: .ellipse, start: CGPoint(x: 210, y: 100), end: CGPoint(x: 260, y: 150), color: .green),
        Annotation(kind: .highlighter, start: CGPoint(x: 20, y: 200), end: CGPoint(x: 180, y: 220)),
        Annotation(kind: .text, start: CGPoint(x: 236, y: 198), end: CGPoint(x: 236, y: 198), text: "Total updates here\nline two",
                   fontSize: .medium),
        Annotation(kind: .step, start: CGPoint(x: 209, y: 125), end: CGPoint(x: 209, y: 125), number: 1),
        Annotation(kind: .step, start: CGPoint(x: 653, y: 281), end: CGPoint(x: 653, y: 281), number: 2),
    ]
    return doc
}

@Suite struct EditDocumentTests {
    @Test func jsonRoundTripKeepsEverything() throws {
        let doc = sampleDocument()
        let data = try doc.encoded()
        let back = try EditDocument.decode(data)
        #expect(back == doc)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["schema"] as? Int == EditDocument.currentSchema)
        #expect(EditDocument.currentSchema == 4)
        let first = try #require((json["annotations"] as? [[String: Any]])?.first)
        #expect(first["kind"] as? String == "arrow")
        #expect(first["color"] as? String == "#F43F72")
        #expect(first["width"] as? String == "regular")
    }

    @Test func newerSchemaIsRefused() throws {
        var doc = sampleDocument()
        doc.schema = EditDocument.currentSchema + 1
        let data = try JSONEncoder().encode(doc)
        #expect(throws: EditDocument.LoadError.newerSchema(EditDocument.currentSchema + 1)) { try EditDocument.decode(data) }
    }

    @Test func stepsRenumberWhenOneIsDeleted() {
        var doc = EditDocument(imageWidth: 100, imageHeight: 100, scale: 1)
        for n in 1...4 { doc.annotations.append(Annotation(kind: .step, start: CGPoint(x: n * 10, y: 10), end: .zero, number: n)) }
        #expect(doc.nextStepNumber == 5)
        let second = doc.annotations[1].id
        doc.delete([second])
        #expect(doc.annotations.compactMap(\.number) == [1, 2, 3])
        #expect(doc.nextStepNumber == 4)
        // Order follows the numbers, not the stacking order.
        doc.arrange([doc.annotations[0].id], .front)
        doc.renumberSteps()
        #expect(doc.annotations.map { $0.number! } == [2, 3, 1])
    }

    @Test func duplicateAndArrange() {
        var doc = sampleDocument()
        let rect = doc.annotations[3].id
        let created = doc.duplicate([rect])
        #expect(doc.annotations.last?.id == created.first)
        #expect(doc.annotations.last?.start == CGPoint(x: 116, y: 116))
        doc.arrange([rect], .back)
        #expect(doc.annotations.first?.id == rect)
        doc.arrange([rect], .forward)
        #expect(doc.annotations[1].id == rect)
        let step = doc.annotations.first { $0.kind == .step }!.id
        doc.duplicate([step])
        #expect(doc.annotations.last?.number == 3)
    }
}

@Suite struct GeometryTests {
    @Test func shiftConstrains() {
        let p = Geometry.constrainAngle(from: .zero, to: CGPoint(x: 100, y: 12))
        #expect(abs(p.y) < 0.001 && abs(p.x - hypot(100, 12)) < 0.001)
        let d = Geometry.constrainAngle(from: .zero, to: CGPoint(x: 50, y: 55))
        #expect(abs(d.x - d.y) < 0.001)
        #expect(Geometry.constrainSquare(from: .zero, to: CGPoint(x: -30, y: 80)) == CGPoint(x: -80, y: 80))
    }

    @Test func hitTesting() {
        let line = Annotation(kind: .line, start: .zero, end: CGPoint(x: 100, y: 0))
        #expect(line.hit(CGPoint(x: 50, y: 4), tolerance: 3))
        #expect(!line.hit(CGPoint(x: 50, y: 10), tolerance: 3))
        let step = Annotation(kind: .step, start: CGPoint(x: 50, y: 50), end: .zero, number: 1)
        #expect(step.hit(CGPoint(x: 60, y: 55), tolerance: 0))
    }
}

@Suite struct RendererTests {
    @Test func outputKeepsFullPixelSizeAt1xAnd2x() throws {
        let doc2 = sampleDocument(scale: 2)
        let out2 = try #require(EditRenderer.render(doc2, original: image(width: 800, height: 500)))
        #expect(out2.width == 800 && out2.height == 500)
        var doc1 = sampleDocument(scale: 1)
        doc1.imageWidth = 800; doc1.imageHeight = 500
        let out1 = try #require(EditRenderer.render(doc1, original: image(width: 800, height: 500)))
        #expect(out1.width == 800 && out1.height == 500)
    }

    @Test func drawsAtImagePointsTimesScale() throws {
        // A black rectangle at (100,100)-(200,160) points: at 2x its stroke lands at pixel (200…, 200…).
        var doc = EditDocument(imageWidth: 400, imageHeight: 250, scale: 2)
        doc.annotations = [Annotation(kind: .highlighter, start: CGPoint(x: 100, y: 100), end: CGPoint(x: 200, y: 160), color: .black)]
        let out = try #require(EditRenderer.render(doc, original: image(width: 800, height: 500, gray: 1)))
        #expect(pixel(out, 300, 260) < 200)    // inside (points 150, 130)
        #expect(pixel(out, 150, 150) == 255)   // outside (points 75, 75)
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return Int(data[(y * image.width + x) * 4])   // red channel; memory rows run top-down
    }
}

@Suite struct StorageTests {
    private func setup() throws -> (EditStorage, URL, UUID) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-edit-\(UUID().uuidString)", isDirectory: true)
        let folder = base.appendingPathComponent("Kappe/2026/12", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Kappe 2026-12-07 at 11.05.32.png")
        try EditStorage.encode(image(width: 800, height: 500), as: .png, scale: 2).write(to: file)
        CaptureAttributes.write(.init(starred: true, note: "keep me"), to: file)
        return (EditStorage(base: base.appendingPathComponent("Support")), file, UUID())
    }

    @Test func saveKeepsOriginalAndReopensEditable() throws {
        let (storage, file, id) = try setup()
        let originalBytes = try Data(contentsOf: file)
        var session = try storage.load(id: id, file: file, scale: 2)
        #expect(session.document.imageSize == CGSize(width: 400, height: 250))
        session.document.annotations = sampleDocument().annotations
        let saved = try storage.save(session.document, id: id, file: file, original: session.original)
        #expect(saved.pixelWidth == 800 && saved.pixelHeight == 500)
        #expect(try Data(contentsOf: try #require(storage.originalURL(id: id))) == originalBytes)
        #expect(try Data(contentsOf: file) != originalBytes)
        #expect(CaptureAttributes.read(from: file) == .init(starred: true, note: "keep me"))
        // Reopening: the original plus the JSON, so every object stays editable.
        let reopened = try storage.load(id: id, file: file, scale: 2)
        #expect(reopened.document == session.document)
        #expect(reopened.original.width == 800)
    }

    @Test func revertPutsTheOriginalBack() throws {
        let (storage, file, id) = try setup()
        let originalBytes = try Data(contentsOf: file)
        var session = try storage.load(id: id, file: file, scale: 2)
        session.document.annotations = [Annotation(kind: .rectangle, start: .zero, end: CGPoint(x: 50, y: 50))]
        try storage.save(session.document, id: id, file: file, original: session.original)
        try storage.revert(id: id, file: file)
        #expect(try Data(contentsOf: file) == originalBytes)
        #expect(storage.originalURL(id: id) == nil)
        #expect(!FileManager.default.fileExists(atPath: storage.editsURL(id: id).path))
        #expect(CaptureAttributes.read(from: file).starred)
        #expect(try storage.load(id: id, file: file, scale: 2).document.annotations.isEmpty)
    }

    // MARK: Changed in another app

    /// Moves "trashed" files into a folder of the test's own, never the user's Trash.
    struct FolderTrash: Trash {
        let folder: URL
        func trash(_ url: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
        }
        var items: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { String($0.dropFirst(37)) }.sorted()
        }
    }

    /// An edited capture whose library file is then rewritten by another app (different pixels and size).
    private func editedThenChangedElsewhere() throws -> (EditStorage, FolderTrash, URL, UUID, Data) {
        let (plain, file, id) = try setup()
        let trash = FolderTrash(folder: plain.originals.deletingLastPathComponent().appendingPathComponent("Trash"))
        let storage = EditStorage(base: plain.originals.deletingLastPathComponent(), trash: trash)
        var session = try storage.load(id: id, file: file, scale: 2)
        session.document.annotations = sampleDocument().annotations
        try storage.save(session.document, id: id, file: file, original: session.original)
        #expect(storage.renderedStamp(id: id) == EditStorage.FileStamp(file))
        #expect(!storage.changedElsewhere(id: id, file: file))
        // Another app saves its own version (a later date, so the change shows even within one second).
        let theirs = try EditStorage.encode(image(width: 600, height: 300, gray: 0.3), as: .png, scale: 2)
        try theirs.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        return (storage, trash, file, id, theirs)
    }

    @Test func openingAFileChangedElsewhereStartsFresh() throws {
        let (storage, trash, file, id, theirs) = try editedThenChangedElsewhere()
        #expect(storage.changedElsewhere(id: id, file: file))
        let session = try storage.load(id: id, file: file, scale: 2)
        #expect(session.startedFresh)
        #expect(session.original.width == 600 && session.original.height == 300)
        #expect(session.document.annotations.isEmpty && session.document.imageSize == CGSize(width: 300, height: 150))
        #expect(try Data(contentsOf: file) == theirs)
        #expect(storage.originalURL(id: id) == nil)
        #expect(!FileManager.default.fileExists(atPath: storage.editsURL(id: id).path))
        #expect(trash.items == [Capture.key(id) + ".json", Capture.key(id) + ".png"])
        // Opening again: an ordinary capture, nothing more to start over.
        #expect(try !storage.load(id: id, file: file, scale: 2).startedFresh)
    }

    @Test func savingOverAFileChangedElsewhereWritesNothing() throws {
        let (storage, trash, file, id, theirs) = try editedThenChangedElsewhere()
        var document = EditDocument(imageWidth: 400, imageHeight: 250, scale: 2)
        document.annotations = [Annotation(kind: .rectangle, start: .zero, end: CGPoint(x: 80, y: 80))]
        #expect(throws: EditStorage.StorageError.changedElsewhere) {
            try storage.save(document, id: id, file: file, original: image(width: 800, height: 500))
        }
        #expect(try Data(contentsOf: file) == theirs)
        #expect(storage.originalURL(id: id) == nil)
        #expect(trash.items.count == 2)
        // The current file is the original now: the next save copies it and works as usual.
        let fresh = try storage.load(id: id, file: file, scale: 2)
        var next = fresh.document
        next.annotations = [Annotation(kind: .rectangle, start: .zero, end: CGPoint(x: 40, y: 40))]
        try storage.save(next, id: id, file: file, original: fresh.original)
        #expect(try Data(contentsOf: try #require(storage.originalURL(id: id))) == theirs)
    }

    @Test func revertingAFileChangedElsewhereKeepsTheirVersion() throws {
        let (storage, trash, file, id, theirs) = try editedThenChangedElsewhere()
        // Revert from the editor (an empty document saved) and the direct revert both leave their file.
        #expect(throws: EditStorage.StorageError.changedElsewhere) {
            try storage.save(EditDocument(imageWidth: 400, imageHeight: 250, scale: 2), id: id, file: file,
                             original: image(width: 800, height: 500))
        }
        #expect(try Data(contentsOf: file) == theirs)
        #expect(trash.items.count == 2)
        #expect(try storage.revert(id: id, file: file).pixelWidth == 600)
        #expect(try Data(contentsOf: file) == theirs)
    }

    @Test func aStarOrNoteIsNotAChange() throws {
        let (plain, file, id) = try setup()
        var session = try plain.load(id: id, file: file, scale: 2)
        session.document.annotations = sampleDocument().annotations
        try plain.save(session.document, id: id, file: file, original: session.original)
        CaptureAttributes.write(.init(starred: false, note: "changed note"), to: file)
        #expect(!plain.changedElsewhere(id: id, file: file))
        #expect(try plain.load(id: id, file: file, scale: 2).document == session.document)
    }

    @Test func savingNothingLeavesTheFileAlone() throws {
        let (storage, file, id) = try setup()
        let before = try Data(contentsOf: file)
        let session = try storage.load(id: id, file: file, scale: 2)
        try storage.save(session.document, id: id, file: file, original: session.original)
        #expect(try Data(contentsOf: file) == before)
        #expect(storage.originalURL(id: id) == nil)
    }
}

@MainActor @Suite struct EditorModelTests {
    @Test func undoRedoBasics() {
        let model = EditorModel(document: EditDocument(imageWidth: 400, imageHeight: 250, scale: 2))
        model.tool = .rectangle
        let id = model.create(at: CGPoint(x: 10, y: 10))!
        model.drag(id, to: CGPoint(x: 60, y: 40), constrain: false)
        model.drag(id, to: CGPoint(x: 90, y: 70), constrain: false)
        model.finishCreate(id)
        #expect(model.document.annotations.count == 1)
        #expect(model.canUndo)

        model.setColor(.blue)
        #expect(model.document[id]?.color == .blue)
        model.undo()
        #expect(model.document[id]?.color == .pink)
        model.undo()   // the whole drag is one step
        #expect(model.document.annotations.isEmpty)
        #expect(!model.canUndo)
        model.redo()
        #expect(model.document[id]?.rect == CGRect(x: 10, y: 10, width: 80, height: 60))
        model.redo()
        #expect(model.document[id]?.color == .blue)
        #expect(!model.canRedo)

        // A new change clears redo.
        model.undo()
        model.selection = [id]
        model.setWidth(.bold)
        #expect(!model.canRedo)
    }

    @Test func clickWithoutDragAddsNothing() {
        let model = EditorModel(document: EditDocument(imageWidth: 400, imageHeight: 250, scale: 1))
        model.tool = .arrow
        let id = model.create(at: CGPoint(x: 10, y: 10))!
        model.finishCreate(id)
        #expect(model.document.annotations.isEmpty)
        #expect(!model.canUndo)
    }

    @Test func stepsCountUpAndRenumberOnDelete() {
        let model = EditorModel(document: EditDocument(imageWidth: 400, imageHeight: 250, scale: 1))
        model.tool = .step
        let ids = (0..<3).map { n -> UUID in
            let id = model.create(at: CGPoint(x: 20 + n * 40, y: 20))!
            model.finishCreate(id)
            return id
        }
        #expect(ids.map { model.document[$0]?.number } == [1, 2, 3])
        model.selection = [ids[0]]
        model.deleteSelection()
        #expect(model.document.annotations.map(\.number) == [1, 2])
        model.undo()
        #expect(model.document.annotations.map(\.number) == [1, 2, 3])
    }

    @Test func emptyTextIsDropped() {
        let model = EditorModel(document: EditDocument(imageWidth: 400, imageHeight: 250, scale: 1))
        model.tool = .text
        let id = model.create(at: CGPoint(x: 20, y: 20))!
        model.finishCreate(id)
        #expect(model.editingText == id)
        model.finishText()
        #expect(model.document.annotations.isEmpty)
        let id2 = model.create(at: CGPoint(x: 20, y: 20))!
        model.finishCreate(id2)
        model.setText(id2, "Hello")
        model.finishText()
        #expect(model.document[id2]?.text == "Hello")
        model.undo()
        #expect(model.document.annotations.isEmpty)
    }
}
