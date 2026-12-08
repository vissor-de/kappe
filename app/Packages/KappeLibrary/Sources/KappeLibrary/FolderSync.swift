// SPDX-License-Identifier: GPL-3.0-or-later

import CoreServices
import Foundation
import ImageIO
import KappeCore
import OSLog

/// An image file in the save folder.
public struct DiskFile: Sendable, Equatable {
    public let relativePath: String
    public let size: Int64
    public let modified: Double   // seconds since 1970
    public let created: Date

    public init(relativePath: String, size: Int64, modified: Double, created: Date) {
        self.relativePath = relativePath
        self.size = size
        self.modified = modified
        self.created = created
    }
}

/// Reads the save folder: image files (png, jpg, heic) and Text notes (.md) by relative path, with size and dates.
/// Hidden files and folders are skipped. Nothing outside the folder is read.
public enum FolderScanner {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    static let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]

    public static func isImage(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// A Text note (.md); only those next to a known capture are indexed (NoteSyncPlan).
    public static func isNote(_ path: String) -> Bool { NoteFile.isNote(path) }

    /// The folder's real path (symlinks resolved), which FSEvents reports.
    public static func root(_ folder: URL) -> String {
        folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Path relative to `root`, or nil when `path` is not inside it (files outside are never touched).
    public static func relative(_ path: String, root: String) -> String? {
        let base = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(base) else { return nil }
        let rel = String(path.dropFirst(base.count))
        return rel.isEmpty ? nil : rel
    }

    /// Every image and note under `folder`. Nil when the folder is missing or unreadable (e.g. an unplugged drive).
    /// `excluding`: real paths of folders inside it to leave out (another capture root nested in this one).
    public static func scan(_ folder: URL, excluding: Set<String> = []) -> [DiskFile]? {
        scan(directory: folder, root: root(folder), excluding: excluding)
    }

    static func scan(directory: URL, root: String, excluding: Set<String> = []) -> [DiskFile]? {
        var isDir: ObjCBool = false
        let resolved = directory.resolvingSymlinksInPath()
        // A folder that cannot be listed must not look empty (every capture in it would count as removed).
        let failure = ScanFailure()
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue,
              (try? FileManager.default.contentsOfDirectory(atPath: resolved.path)) != nil,
              let enumerator = FileManager.default.enumerator(at: resolved, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                              errorHandler: { _, _ in failure.failed = true; return true })
        else { return nil }
        var files: [DiskFile] = []
        for case let url as URL in enumerator {
            if !excluding.isEmpty, excluding.contains(url.standardizedFileURL.path) {
                enumerator.skipDescendants()
                continue
            }
            guard isImage(url.path) || isNote(url.path), let file = file(at: url, root: root) else { continue }
            files.append(file)
        }
        // A subfolder that could not be read: the scan is incomplete, so it is not used at all.
        return failure.failed ? nil : files
    }

    private final class ScanFailure: @unchecked Sendable {
        var failed = false
    }

    static func file(at url: URL, root: String) -> DiskFile? {
        guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
              let rel = relative(url.standardizedFileURL.path, root: root) else { return nil }
        let modified = values.contentModificationDate ?? Date(timeIntervalSince1970: 0)
        return DiskFile(relativePath: rel, size: Int64(values.fileSize ?? 0), modified: modified.timeIntervalSince1970,
                        created: values.creationDate ?? modified)
    }
}

/// The diff between index and folder. Pure: no disk or database access.
public struct SyncPlan: Equatable, Sendable {
    public var moves: [(id: UUID, file: DiskFile)] = []
    public var deletions: [UUID] = []
    public var stats: [(id: UUID, file: DiskFile, contentChanged: Bool)] = []
    /// Deleted rows whose file is back (same path, or same size and date at a new path).
    public var restores: [(id: UUID, file: DiskFile)] = []
    public var imports: [DiskFile] = []

    public static func == (a: SyncPlan, b: SyncPlan) -> Bool {
        a.moves.map { "\($0.id)\($0.file.relativePath)" } == b.moves.map { "\($0.id)\($0.file.relativePath)" }
            && a.deletions == b.deletions && a.imports == b.imports
            && a.stats.map { "\($0.id)\($0.contentChanged)" } == b.stats.map { "\($0.id)\($0.contentChanged)" }
            && a.restores.map { "\($0.id)\($0.file.relativePath)" } == b.restores.map { "\($0.id)\($0.file.relativePath)" }
    }

    public var isEmpty: Bool { moves.isEmpty && deletions.isEmpty && stats.isEmpty && restores.isEmpty && imports.isEmpty }

    /// `indexed`: the active rows in scope plus every deleted row. `disk`: the files in scope.
    /// Matching is by path; a file that left one path and appeared at another with the same size and
    /// modification date (or, for rows without stats yet, the same file name) is a move. No hashing.
    public static func make(indexed: [IndexedFile], disk: [DiskFile]) -> SyncPlan {
        var plan = SyncPlan()
        var active: [String: IndexedFile] = [:]
        var deletedByPath: [String: IndexedFile] = [:]
        var deletedByStats: [String: [IndexedFile]] = [:]
        for row in indexed {
            if row.deleted {
                deletedByPath[row.relativePath] = row
                if let key = statsKey(row.size, row.modified) { deletedByStats[key, default: []].append(row) }
            } else {
                active[row.relativePath] = row
            }
        }

        var unmatched: [DiskFile] = []
        for file in disk.sorted(by: { $0.relativePath < $1.relativePath }) {
            if let row = active.removeValue(forKey: file.relativePath) {
                if row.size != file.size || row.modified != file.modified {
                    // No stats yet (saved before sync existed, or just now by Kappe): fill them in.
                    let changed = row.size != nil && row.modified != nil
                    plan.stats.append((row.id, file, changed))
                }
            } else {
                unmatched.append(file)
            }
        }

        // Moves and renames inside the folder.
        let missing = active.values.sorted { $0.relativePath < $1.relativePath }
        var gone: [IndexedFile] = []
        for row in missing {
            let index = unmatched.firstIndex { file in
                if let size = row.size, let modified = row.modified { return file.size == size && file.modified == modified }
                return (file.relativePath as NSString).lastPathComponent == (row.relativePath as NSString).lastPathComponent
            }
            if let index {
                plan.moves.append((row.id, unmatched.remove(at: index)))
            } else {
                gone.append(row)
            }
        }
        plan.deletions = gone.map(\.id)

        // Files that came back, then new files.
        for file in unmatched {
            if let row = deletedByPath[file.relativePath] {
                plan.restores.append((row.id, file))
            } else if let key = statsKey(file.size, file.modified), var rows = deletedByStats[key], !rows.isEmpty {
                plan.restores.append((rows.removeFirst().id, file))
                deletedByStats[key] = rows
            } else {
                plan.imports.append(file)
            }
        }
        return plan
    }

    private static func statsKey(_ size: Int64?, _ modified: Double?) -> String? {
        guard let size, let modified else { return nil }
        return "\(size)|\(modified)"
    }
}

/// The diff between indexed notes and the .md files of a folder. Pure: no disk or database access.
/// Notes are matched by path only: a note file changed outside Kappe is read again, a removed one is
/// marked deleted (and comes back if its file does), and a new .md file next to a capture that has no
/// note yet is attached to it. Any other .md file is ignored.
public struct NoteSyncPlan: Equatable, Sendable {
    public var updates: [(id: UUID, file: DiskFile)] = []
    public var deletions: [UUID] = []
    public var restores: [(id: UUID, file: DiskFile)] = []
    public var attaches: [(captureID: UUID, file: DiskFile)] = []
    public var ignored: [DiskFile] = []

    public static func == (a: NoteSyncPlan, b: NoteSyncPlan) -> Bool {
        a.updates.map { "\($0.id)\($0.file.relativePath)" } == b.updates.map { "\($0.id)\($0.file.relativePath)" }
            && a.deletions == b.deletions && a.ignored == b.ignored
            && a.restores.map { "\($0.id)\($0.file.relativePath)" } == b.restores.map { "\($0.id)\($0.file.relativePath)" }
            && a.attaches.map { "\($0.captureID)\($0.file.relativePath)" } == b.attaches.map { "\($0.captureID)\($0.file.relativePath)" }
    }

    public var isEmpty: Bool { updates.isEmpty && deletions.isEmpty && restores.isEmpty && attaches.isEmpty }

    /// `indexed`: the note rows in scope plus every deleted one. `disk`: the .md files in scope.
    /// `captures`: image path to capture id for the root's captures; `withNotes`: captures that have a note.
    public static func make(indexed: [IndexedNote], disk: [DiskFile], captures: [String: UUID], withNotes: Set<UUID>) -> NoteSyncPlan {
        var plan = NoteSyncPlan()
        var active: [String: IndexedNote] = [:]
        var deleted: [String: IndexedNote] = [:]
        for row in indexed {
            if row.deleted { deleted[row.relativePath] = row } else { active[row.relativePath] = row }
        }
        // Image path without its extension, for "same folder, same base name".
        var captureByBase: [String: UUID] = [:]
        for (path, id) in captures { captureByBase[(path as NSString).deletingPathExtension] = id }
        var noted = withNotes
        for file in disk.sorted(by: { $0.relativePath < $1.relativePath }) {
            if let row = active.removeValue(forKey: file.relativePath) {
                if row.size != file.size || row.modified != file.modified { plan.updates.append((row.id, file)) }
            } else if let row = deleted[file.relativePath] {
                plan.restores.append((row.id, file))
            } else if let capture = captureByBase[(file.relativePath as NSString).deletingPathExtension], !noted.contains(capture) {
                plan.attaches.append((capture, file))
                noted.insert(capture)
            } else {
                plan.ignored.append(file)
            }
        }
        plan.deletions = active.values.map(\.id).sorted { $0.uuidString < $1.uuidString }
        return plan
    }
}

/// Keeps the index in line with the save folder: a full rescan at launch, then FSEvents.
/// Removed or trashed files mark their capture deleted; renames and moves inside the folder update the
/// path; new images dropped in are imported (star and note restored from the file's attributes).
public actor FolderSync {
    public struct Summary: Sendable, Equatable {
        public var moved = 0, deleted = 0, imported = 0, restored = 0, updated = 0
        /// The folder could not be read (unplugged drive, no permission): nothing was changed.
        public var unreadable = false
        /// Note rows changed (read again, deleted, restored or attached).
        public var notes = 0
        public var files = 0
        public var seconds = 0.0
    }

    private let store: CaptureStore
    public nonisolated let folder: URL
    /// The `root` column of this folder's rows: nil for the save folder, its path for an earlier one.
    public nonisolated let rowRoot: String?
    private let root: String
    /// Real paths of other capture roots inside this folder; their files belong to them.
    private let excluded: Set<String>
    private let log = Logger(subsystem: "pro.kappe.Kappe", category: "sync")
    /// Called after captures were imported or restored (their text is pending).
    private let onNewText: @Sendable () -> Void

    /// `isSaveFolder` false: an earlier save folder whose captures were kept where they are.
    public init(store: CaptureStore, folder: URL, isSaveFolder: Bool = true, excluding: [URL] = [],
                onNewText: @escaping @Sendable () -> Void = {}) {
        self.store = store
        self.folder = folder
        rowRoot = isSaveFolder ? nil : Capture.rootPath(folder)
        root = FolderScanner.root(folder)
        excluded = Set(excluding.map(FolderScanner.root).filter { $0 != FolderScanner.root(folder) })
        self.onNewText = onNewText
    }

    /// The whole folder against the whole index (launch). Skipped when the folder cannot be read,
    /// so an unplugged drive does not mark every capture deleted.
    @discardableResult
    public func fullRescan() async throws -> Summary {
        let started = Date()
        guard let disk = FolderScanner.scan(folder, excluding: excluded) else {
            log.error("Capture folder unreadable, rescan skipped: \(self.folder.path, privacy: .private)")
            var summary = Summary()
            summary.unreadable = true
            return summary
        }
        let images = disk.filter { FolderScanner.isImage($0.relativePath) }
        let notes = disk.filter { FolderScanner.isNote($0.relativePath) }
        let indexed = try await store.indexedFiles(root: rowRoot)
        var summary = try await apply(SyncPlan.make(indexed: indexed, disk: images))
        summary.notes = try await syncNotes(disk: notes) { _ in true }
        summary.files = images.count
        summary.seconds = Date().timeIntervalSince(started)
        log.info("Rescan: \(disk.count) files in \(Int(summary.seconds * 1000)) ms; moved \(summary.moved), deleted \(summary.deleted), imported \(summary.imported), restored \(summary.restored), updated \(summary.updated)")
        return summary
    }

    /// FSEvents paths (absolute). Only these paths, and folders among them, are compared.
    @discardableResult
    public func handle(paths: [String]) async throws -> Summary {
        var scopeFiles: Set<String> = []
        var scopeFolders: Set<String> = []
        var disk: [String: DiskFile] = [:]
        var noteFiles: Set<String> = []
        var noteDisk: [String: DiskFile] = [:]
        for path in paths {
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            if standardized == root { return try await fullRescan() }
            guard let rel = FolderScanner.relative(standardized, root: root),
                  !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  !excluded.contains(where: { standardized == $0 || standardized.hasPrefix($0 + "/") }) else { continue }
            let url = URL(fileURLWithPath: standardized)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir) {
                if isDir.boolValue {
                    // Unreadable: leave its captures alone rather than treat it as empty.
                    guard let files = FolderScanner.scan(directory: url, root: root, excluding: excluded) else { continue }
                    scopeFolders.insert(rel)
                    for file in files {
                        if FolderScanner.isNote(file.relativePath) { noteDisk[file.relativePath] = file } else { disk[file.relativePath] = file }
                    }
                } else if FolderScanner.isImage(rel) {
                    scopeFiles.insert(rel)
                    if let file = FolderScanner.file(at: url, root: root) { disk[file.relativePath] = file }
                } else if FolderScanner.isNote(rel) {
                    noteFiles.insert(rel)
                    if let file = FolderScanner.file(at: url, root: root) { noteDisk[file.relativePath] = file }
                }
            } else {
                // Gone: a file, or a folder with files in it.
                scopeFiles.insert(rel)
                scopeFolders.insert(rel)
                noteFiles.insert(rel)
            }
        }
        guard !scopeFiles.isEmpty || !scopeFolders.isEmpty || !noteFiles.isEmpty else { return Summary() }
        var summary = Summary()
        if !scopeFiles.isEmpty || !scopeFolders.isEmpty {
            let indexed = try await store.indexedFiles(root: rowRoot).filter { row in
                row.deleted || scopeFiles.contains(row.relativePath)
                    || scopeFolders.contains { row.relativePath.hasPrefix($0 + "/") }
            }
            summary = try await apply(SyncPlan.make(indexed: indexed, disk: Array(disk.values)))
        }
        let folders = scopeFolders
        summary.notes = try await syncNotes(disk: Array(noteDisk.values)) { path in
            noteFiles.contains(path) || folders.contains { path.hasPrefix($0 + "/") }
        }
        return summary
    }

    /// Notes in scope (`inScope` on a note's path) against the .md files found there.
    private func syncNotes(disk: [DiskFile], inScope: (String) -> Bool) async throws -> Int {
        let indexed = try await store.indexedNotes(root: rowRoot).filter { $0.deleted || inScope($0.relativePath) }
        // A new note can only attach to a capture next to it; without new files the captures are not read.
        let known = Set(indexed.map(\.relativePath))
        let captures = disk.contains { !known.contains($0.relativePath) }
            ? try await store.captureImagePaths(root: rowRoot) : (paths: [:], withNotes: [])
        let plan = NoteSyncPlan.make(indexed: indexed, disk: disk, captures: captures.paths, withNotes: captures.withNotes)
        guard !plan.isEmpty else { return 0 }
        var changes = NoteSyncChanges()
        for (id, file) in plan.updates {
            guard let read = readNote(file) else { continue }
            changes.updates.append(.init(id: id, title: read.title, body: read.body, size: file.size, modified: file.modified))
        }
        for (id, file) in plan.restores {
            guard let read = readNote(file) else { continue }
            changes.restores.append(.init(id: id, title: read.title, body: read.body, size: file.size, modified: file.modified))
        }
        changes.deletions = plan.deletions
        for (captureID, file) in plan.attaches {
            guard let read = readNote(file) else { continue }
            let created = read.meta.created ?? file.created
            let note = Note(captureID: captureID, relativePath: file.relativePath, root: rowRoot, title: read.title, createdAt: created,
                            modifiedAt: Date(timeIntervalSince1970: file.modified), fileSize: file.size, fileMtime: file.modified)
            changes.inserts.append((note, read.body))
        }
        try await store.applyNotes(changes)
        let count = changes.updates.count + changes.restores.count + changes.deletions.count + changes.inserts.count
        log.info("Notes: \(changes.updates.count) read again, \(changes.deletions.count) deleted, \(changes.restores.count) restored, \(changes.inserts.count) attached")
        return count
    }

    /// A note file's front matter, body and title (from the body). Nil when it is not UTF-8 text.
    private func readNote(_ file: DiskFile) -> (meta: NoteFile.Meta, body: String, title: String)? {
        let url = folder.appendingPathComponent(file.relativePath)
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            log.error("Note not readable as text, skipped: \(file.relativePath, privacy: .private)")
            return nil
        }
        let parsed = NoteFile.parse(text)
        return (parsed.meta, parsed.body, NoteFile.title(of: parsed.body))
    }

    private func apply(_ plan: SyncPlan) async throws -> Summary {
        var summary = Summary()
        guard !plan.isEmpty else { return summary }
        var changes = FileSyncChanges()
        changes.moves = plan.moves.map { .init(id: $0.id, relativePath: $0.file.relativePath, size: $0.file.size, modified: $0.file.modified) }
        changes.deletions = plan.deletions
        changes.stats = plan.stats.map { .init(id: $0.id, size: $0.file.size, modified: $0.file.modified, contentChanged: $0.contentChanged) }
        for (id, file) in plan.restores {
            let url = folder.appendingPathComponent(file.relativePath)
            let attributes = CaptureAttributes.read(from: url)
            changes.restores.append(.init(id: id, size: file.size, modified: file.modified, starred: attributes.starred, note: attributes.note))
            // A file that came back at a new path also moves.
            changes.moves.append(.init(id: id, relativePath: file.relativePath, size: file.size, modified: file.modified))
        }
        changes.imports = plan.imports.compactMap(makeImport)
        try await store.apply(changes)
        summary.moved = plan.moves.count
        summary.deleted = plan.deletions.count
        summary.updated = plan.stats.count
        summary.restored = plan.restores.count
        summary.imported = changes.imports.count
        if summary.imported > 0 || summary.restored > 0 || plan.stats.contains(where: \.contentChanged) { onNewText() }
        return summary
    }

    /// A capture for a file dropped into the folder: unknown source app, created at the file's creation
    /// date, size from the image header, scale from its DPI, star and note from its attributes.
    private func makeImport(_ file: DiskFile) -> FileSyncChanges.Import? {
        let url = folder.appendingPathComponent(file.relativePath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            log.error("Not an image, skipped: \(file.relativePath, privacy: .private)")
            return nil
        }
        let dpi = (props[kCGImagePropertyDPIWidth] as? Double) ?? 72
        let attributes = CaptureAttributes.read(from: url)
        let capture = Capture(
            fileName: (file.relativePath as NSString).lastPathComponent,
            relativePath: file.relativePath,
            createdAt: file.created,
            width: width, height: height,
            scale: max(1, (dpi / 72 * 4).rounded() / 4),
            note: attributes.note,
            starred: attributes.starred,
            onShelf: false,
            textStatus: .pending,
            root: rowRoot)
        return .init(capture: capture, size: file.size, modified: file.modified)
    }
}

/// FSEvents on the save folder: file-level, recursive. Delivers changed paths, or nil when the
/// stream lost events and a full rescan is needed.
public final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "pro.kappe.folder-watcher", qos: .utility)
    private let handler: @Sendable ([String]?) -> Void

    public init(folder: URL, latency: TimeInterval = 1.0, handler: @escaping @Sendable ([String]?) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let rescan: FSEventStreamEventFlags = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
            let needsRescan = (0..<count).contains { flags[$0] & rescan != 0 }
            watcher.handler(needsRescan ? nil : list)
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        stream = FSEventStreamCreate(nil, callback, &context, [FolderScanner.root(folder)] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
