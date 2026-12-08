// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import OSLog

/// Moves captures into a new save folder ("Move your captures to the new folder?" › Move).
/// Each file keeps its path below the folder (YYYY/MM/…) and its extended attributes; a name that is
/// taken gets " 2", " 3", … like new captures. Files never get overwritten.
public enum FolderMover {
    public struct Result: Sendable {
        /// Captures now in the new folder, at this path relative to it.
        public var moved: [(id: UUID, relativePath: String)] = []
        /// Captures whose file could not be moved (missing, unreadable root, disk full). They stay where they are.
        public var failed: [UUID] = []
        /// Captures whose Text note (.md beside the image) moved with them, to the new image's base name.
        public var movedNotes: Set<UUID> = []
    }

    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "sync")

    /// `saveFolder`: the current save folder (for captures without a root of their own).
    /// `progress` gets (done, total) after each file.
    public static func move(_ captures: [Capture], saveFolder: URL, to newFolder: URL,
                            progress: @Sendable (Int, Int) -> Void = { _, _ in }) -> Result {
        let fm = FileManager.default
        var result = Result()
        var touchedFolders: Set<URL> = []
        let target = newFolder.standardizedFileURL
        for (index, capture) in captures.enumerated() {
            defer { progress(index + 1, captures.count) }
            let source = capture.fileURL(saveFolder: saveFolder).standardizedFileURL
            guard fm.fileExists(atPath: source.path) else {
                result.failed.append(capture.id)
                continue
            }
            do {
                let relative = try moveFile(source, relativePath: capture.relativePath, into: target)
                result.moved.append((capture.id, relative))
                // Moving keeps extended attributes; write them again if a copy across volumes lost them.
                let destination = target.appendingPathComponent(relative)
                let wanted = CaptureAttributes.Values(starred: capture.starred, note: capture.note)
                if CaptureAttributes.read(from: destination) != wanted { CaptureAttributes.write(wanted, to: destination) }
                touchedFolders.insert(source.deletingLastPathComponent())
                if moveNote(besides: source, to: destination) { result.movedNotes.insert(capture.id) }
            } catch {
                log.error("Move failed for \(capture.relativePath, privacy: .private): \(error.logSummary, privacy: .public)")
                result.failed.append(capture.id)
            }
        }
        let roots = Set(captures.compactMap(\.root).map { URL(fileURLWithPath: $0).standardizedFileURL.path })
            .union([saveFolder.standardizedFileURL.path, target.path])
        removeEmptyFolders(touchedFolders, stopAt: roots)
        return result
    }

    /// The Text note next to an image goes with it, renamed after the image's new name. Never overwrites.
    static func moveNote(besides image: URL, to newImage: URL) -> Bool {
        let fm = FileManager.default
        let note = image.deletingPathExtension().appendingPathExtension(NoteFile.fileExtension)
        let target = newImage.deletingPathExtension().appendingPathExtension(NoteFile.fileExtension)
        guard fm.fileExists(atPath: note.path), !fm.fileExists(atPath: target.path) else { return false }
        do {
            try fm.moveItem(at: note, to: target)
            return true
        } catch {
            log.error("Note move failed for \(note.lastPathComponent, privacy: .private): \(error.logSummary, privacy: .public)")
            return false
        }
    }

    /// Moves one file to the same relative path under `folder`, or the next free " N" name. Returns the new relative path.
    static func moveFile(_ source: URL, relativePath: String, into folder: URL) throws -> String {
        let fm = FileManager.default
        let directoryPath = (relativePath as NSString).deletingLastPathComponent
        let directory = directoryPath.isEmpty ? folder : folder.appendingPathComponent(directoryPath, isDirectory: true)
        try Paths.ensureDirectory(directory)
        let name = (relativePath as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        for n in 1...10_000 {
            let candidate = n == 1 ? name : FileStore.fileName(base: base, index: n, fileExtension: ext)
            let destination = directory.appendingPathComponent(candidate)
            if destination.standardizedFileURL.path == source.path {
                return relative(directoryPath, candidate)   // already there
            }
            if fm.fileExists(atPath: destination.path) { continue }
            do {
                try fm.moveItem(at: source, to: destination)
                return relative(directoryPath, candidate)
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: directory.path])
    }

    private static func relative(_ directory: String, _ name: String) -> String {
        directory.isEmpty ? name : directory + "/" + name
    }

    /// Month and year folders the move left empty (or holding only .DS_Store) are removed,
    /// at most two levels up from the file. Capture roots themselves always stay.
    private static func removeEmptyFolders(_ folders: Set<URL>, stopAt roots: Set<String>) {
        let fm = FileManager.default
        for folder in folders {
            var current = folder
            for _ in 0..<2 {
                guard !roots.contains(current.standardizedFileURL.path),
                      let items = try? fm.contentsOfDirectory(atPath: current.path),
                      items.allSatisfy({ $0 == ".DS_Store" }),
                      (try? fm.removeItem(at: current)) != nil else { break }
                current = current.deletingLastPathComponent()
            }
        }
    }
}
