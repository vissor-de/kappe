// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import OSLog
import KappeCore

/// Renames a capture's file to "<AI title> 2026-12-07 at 11.05.32.png" and records the new path and
/// stats in the index first thing after the move, so the folder sync treats it as Kappe's own change
/// (and, if FSEvents comes first, as a move of the same capture: never a delete and an import).
public enum CaptureRenamer {
    public enum Skip: Error, Equatable {
        /// The user's own title wins over the AI title.
        case userTitle
        /// A name given outside Kappe (Finder) is kept.
        case customName
        case missingFile
    }

    /// The new relative path, or nil when the name is already right.
    @discardableResult
    public static func rename(_ capture: Capture, to title: String, saveFolder: URL, store: CaptureStore,
                              timeZone: TimeZone = .current) async throws -> String? {
        guard (capture.title ?? "").isEmpty else { throw Skip.userTitle }
        guard CaptureFileName.isKappeName(capture.fileName, date: capture.createdAt, timeZone: timeZone) else { throw Skip.customName }
        guard let base = CaptureFileName.base(title: title, date: capture.createdAt, timeZone: timeZone) else { return nil }
        let source = capture.fileURL(saveFolder: saveFolder)
        guard FileManager.default.fileExists(atPath: source.path) else { throw Skip.missingFile }
        let directory = source.deletingLastPathComponent()
        let ext = (capture.fileName as NSString).pathExtension
        let name = CaptureFileName.available(base: base, fileExtension: ext.isEmpty ? "png" : ext, in: directory, current: capture.fileName)
        guard name != capture.fileName else { return nil }
        let target = directory.appendingPathComponent(name)
        try FileManager.default.moveItem(at: source, to: target)
        let folder = (capture.relativePath as NSString).deletingLastPathComponent
        let relativePath = folder.isEmpty ? name : folder + "/" + name
        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970
        do {
            try await store.recordRename(id: capture.id, relativePath: relativePath, size: size, modified: modified)
        } catch {
            try? FileManager.default.moveItem(at: target, to: source)   // keep file and index in step
            throw error
        }
        await renameNote(of: capture, from: source, to: target, relativePath: relativePath, store: store)
        return relativePath
    }

    /// The capture's Text note keeps the image's base name: renamed with it, index first as for the image.
    static func renameNote(of capture: Capture, from oldImage: URL, to newImage: URL, relativePath: String,
                           store: CaptureStore) async {
        guard let note = try? await store.note(forCapture: capture.id) else { return }
        let fm = FileManager.default
        let source = oldImage.deletingPathExtension().appendingPathExtension(NoteFile.fileExtension)
        let target = newImage.deletingPathExtension().appendingPathExtension(NoteFile.fileExtension)
        guard source.lastPathComponent == (note.relativePath as NSString).lastPathComponent,
              fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path),
              (try? fm.moveItem(at: source, to: target)) != nil else { return }
        let attributes = try? fm.attributesOfItem(atPath: target.path)
        do {
            try await store.moveNote(id: note.id, relativePath: NoteFile.relativePath(forImage: relativePath),
                                     size: (attributes?[.size] as? NSNumber)?.int64Value,
                                     mtime: (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970)
        } catch {
            // The folder sync finds the note at its new name on the next scan.
            Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")
                .error("Renamed note not recorded: \(error.logSummary, privacy: .public)")
        }
    }
}
