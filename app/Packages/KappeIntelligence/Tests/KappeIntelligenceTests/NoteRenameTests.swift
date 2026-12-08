// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import KappeIntelligence
import KappeCore
import Testing

/// Automatic names (Phase 10) rename a capture's Text note with its image (Phase 11).
@Suite struct NoteRenameTests {
    @Test func theNoteKeepsTheImagesBaseName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-rename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = CaptureStore(database: try IndexDatabase(url: root.appendingPathComponent("index.sqlite")))
        let utc = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_796_637_932)   // 2026-12-07 10:05:32 UTC
        let name = "Kappe 2026-12-07 at 10.05.32.png"
        try Data([0x89]).write(to: root.appendingPathComponent(name))
        let capture = Capture(fileName: name, relativePath: name, createdAt: date, width: 8, height: 6, scale: 1)
        try await store.insert(capture)
        let note = Note(captureID: capture.id, relativePath: NoteFile.relativePath(forImage: name), title: "Rates", createdAt: date)
        try Data("Rates".utf8).write(to: root.appendingPathComponent(note.relativePath))
        try await store.insertNote(note, body: "Rates")

        let path = try #require(try await CaptureRenamer.rename(capture, to: "Shipping rates", saveFolder: root, store: store, timeZone: utc))
        let moved = try #require(try await store.note(id: note.id))
        #expect(moved.relativePath == NoteFile.relativePath(forImage: path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(moved.relativePath).path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(note.relativePath).path))
    }
}
