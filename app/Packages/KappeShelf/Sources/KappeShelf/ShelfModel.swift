// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
import Observation
import OSLog

/// The Shelf's content: captures with on_shelf = true from the index, newest first, their
/// thumbnails and the selection. The panel and tiles in the app only draw this.
@MainActor
@Observable
public final class ShelfModel {
    public private(set) var items: [Capture] = []
    public var selection = ShelfSelection()
    public private(set) var thumbnails: [UUID: CGImage] = [:]

    @ObservationIgnored private let store: CaptureStore?
    @ObservationIgnored private let cache: ThumbnailCache
    @ObservationIgnored private let folder: @MainActor () -> URL
    @ObservationIgnored private var loading: Set<UUID> = []
    @ObservationIgnored private let log = Logger(subsystem: "pro.kappe.Kappe", category: "shelf")

    /// `folder` is the library folder that `relative_path` is relative to.
    public init(store: CaptureStore?, cache: ThumbnailCache, folder: @escaping @MainActor () -> URL) {
        self.store = store
        self.cache = cache
        self.folder = folder
    }

    public var order: [UUID] { items.map(\.id) }

    public func fileURL(for capture: Capture) -> URL {
        capture.fileURL(saveFolder: folder())
    }

    public func reload() async {
        guard let store else { return }
        do {
            items = try await store.onShelf()
            selection.keep(only: order)
            let ids = Set(order)
            thumbnails = thumbnails.filter { ids.contains($0.key) }
        } catch {
            log.error("Shelf reload failed: \(error.logSummary, privacy: .public)")
        }
    }

    /// The capture's file changed (saved in the editor): its thumbnail is made again from the file.
    /// The old one stays on screen until the new one is ready.
    public func reloadThumbnail(id: UUID) {
        cache.invalidate(id: id)
        guard let capture = items.first(where: { $0.id == id }) else { return }
        let cache = cache, source = fileURL(for: capture)
        Task {
            let box = await Task.detached(priority: .userInitiated) { ThumbBox(cache.thumbnail(id: id, source: source)) }.value
            if let image = box.image { thumbnails[id] = image }
        }
    }

    /// The Shelf was hidden: its thumbnails leave memory (about 0.9 MB each) except `keeping` (the menu
    /// panel's four). They load again from the disk cache when the Shelf comes back.
    public func releaseThumbnails(keeping: Set<UUID> = []) {
        thumbnails = thumbnails.filter { keeping.contains($0.key) }
    }

    /// Loads the thumbnail off the main thread once; `thumbnails` updates when it is ready.
    public func loadThumbnail(for capture: Capture) {
        guard thumbnails[capture.id] == nil, !loading.contains(capture.id) else { return }
        loading.insert(capture.id)
        let cache = cache, id = capture.id, source = fileURL(for: capture)
        Task {
            let image = await Task.detached(priority: .utility) { ThumbBox(cache.thumbnail(id: id, source: source)) }.value
            loading.remove(id)
            if let image = image.image { thumbnails[id] = image }
        }
    }

    // MARK: Actions

    /// Clear Shelf: every capture leaves the Shelf; files and Library rows stay.
    public func clear() async {
        do {
            try await store?.clearShelf()
        } catch {
            log.error("Clear Shelf failed: \(error.logSummary, privacy: .public)")
        }
        selection.clear()
        await reload()
    }

    public func toggleStar(_ id: UUID) async {
        guard let capture = items.first(where: { $0.id == id }) else { return }
        do {
            try await store?.setStarred(id: id, !capture.starred)
            await store?.mirrorAttributes(id: id, folder: folder())
        } catch {
            log.error("Star failed: \(error.logSummary, privacy: .public)")
        }
        await reload()
    }

    /// Moves the files to the Trash and marks the rows deleted (which also takes them off the Shelf).
    /// Returns the failures (the files stay where they are).
    @discardableResult
    public func delete(_ ids: [UUID]) async -> CaptureTrash.Failures {
        let targets = ids.compactMap { id in items.first { $0.id == id } }
        let failures = await CaptureTrash.trash(targets, folder: folder(), store: store, cache: cache)
        await reload()
        return failures
    }
}

/// Delete, shared by the Shelf and the Library: the file goes to the Trash, the row is marked
/// deleted (which also takes it off the Shelf) and its thumbnail is dropped. The editor's original and
/// edit JSON in Application Support follow it to the Trash, as with the auto cleanup; the Text note
/// stays (the Text view shows its source as gone). Put back, the image comes back through the folder
/// sync under the same id, so an original and edit JSON put back too are used by the editor again.
public enum CaptureTrash {
    /// Captures that stayed, and the first reason (never deleted permanently: a volume without a Trash keeps the file).
    public struct Failures: Sendable {
        public var count = 0
        public var first: (any Error)?
        public init() {}
    }

    @discardableResult
    public static func trash(_ captures: [Capture], folder: URL, store: CaptureStore?, cache: ThumbnailCache,
                             editFiles: EditFiles = EditFiles(), trash: any Trash = SystemTrash()) async -> Failures {
        let log = Logger(subsystem: "pro.kappe.Kappe", category: "trash")
        var failures = Failures()
        for capture in captures {
            let url = capture.fileURL(saveFolder: folder)
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try trash.trash(url)
                }
                try await store?.markDeleted(id: capture.id)
                cache.invalidate(id: capture.id)
                for file in editFiles.files(for: capture.id) where FileManager.default.fileExists(atPath: file.path) {
                    do {
                        try trash.trash(file)
                    } catch {
                        // The capture is deleted; a leftover original only takes space and is used again if it comes back.
                        log.error("Delete: \(file.lastPathComponent, privacy: .private) stayed in Application Support: \(error.logSummary, privacy: .public)")
                    }
                }
            } catch {
                failures.count += 1
                if failures.first == nil { failures.first = error }
                log.error("Delete failed for \(url.lastPathComponent, privacy: .private): \(error.logSummary, privacy: .public)")
            }
        }
        return failures
    }
}

public struct ThumbBox: @unchecked Sendable {   // CGImage is immutable
    public let image: CGImage?
    public init(_ image: CGImage?) { self.image = image }
}
