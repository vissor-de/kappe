// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import KappeCore

@Suite struct TemporaryFilesTests {
    @Test func shareCopiesOlderThanADayGo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-share-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        let old = folder.appendingPathComponent("Kappe 2026-12-06 at 09.00.00.png")
        let fresh = folder.appendingPathComponent("Kappe 2026-12-08 at 09.00.00.png")
        try Data("old".utf8).write(to: old)
        try Data("new".utf8).write(to: fresh)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-25 * 3600)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-23 * 3600)], ofItemAtPath: fresh.path)
        #expect(TemporaryFiles.removeOld(in: folder, now: now) == 1)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(TemporaryFiles.removeOld(in: folder.appendingPathComponent("missing"), now: now) == 0)
    }

    @Test func shareFolderIsInTheTemporaryDirectory() {
        #expect(TemporaryFiles.shareFolder.lastPathComponent == "Kappe share")
        #expect(TemporaryFiles.shareFolder.deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL)
    }
}
