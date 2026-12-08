// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import KappeLibrary
import KappeVision
import Observation
import OSLog

/// Background work for the Library: text recognition (KappeVision) and keeping the index in line
/// with every capture folder (KappeLibrary). Started at launch.
///
/// Capture folders: the save folder, plus earlier save folders whose captures were kept where they
/// were (rows with a `root`). Each is rescanned at launch and watched with FSEvents. A folder that
/// cannot be read (unplugged drive) is skipped, so its captures are never marked deleted.
@MainActor
final class LibraryServices {
    static let shared = LibraryServices()

    private var recognition: TextRecognitionQueue?
    private var syncs: [FolderSync] = []
    private var watchers: [FolderWatcher] = []
    /// True while the save folder is being changed: settings changes must not restart the syncs then.
    private var switchingFolder = false
    /// When the launch rescans finished (the Library matches the folders).
    private(set) var readyAt: Date?
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "sync")

    func start() {
        guard let store = AppServices.captureStore else { return }
        let settings = Settings.shared
        let queue = TextRecognitionQueue(store: store, folder: settings.saveFolder, enabled: settings.recognizeText)
        recognition = queue
        Task {
            await queue.setOnFinished { id in await AutomaticNames.shared.textFinished(id) }   // Apple Intelligence names it next
            await queue.start()
        }
        Task {
            // The auto cleanup runs once the launch rescans are done (the index then matches the folders).
            for rescan in await startSyncs(store: store) { await rescan.value }
            readyAt = Date()
            CleanupService.shared.start()
        }
        observeSettings()
    }

    /// After every capture: its text is pending.
    func captureSaved() {
        guard let recognition else { return }
        Task { await recognition.kick() }
    }

    // MARK: Save folder change

    /// Captures in the current save folder that a folder change would affect.
    func capturesInSaveFolder() async -> Int {
        (try? await AppServices.captureStore?.countInSaveFolder()) ?? 0
    }

    /// Switches the save folder. `move`: every capture's file goes into the new folder first (keeping
    /// YYYY/MM and its attributes); otherwise captures keep working from where they are.
    /// Never marks a capture deleted. Returns false when the new folder cannot be used.
    @discardableResult
    func changeSaveFolder(to newFolder: URL, move: Bool, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> Bool {
        let settings = Settings.shared
        let oldFolder = settings.saveFolder
        guard Capture.rootPath(newFolder) != Capture.rootPath(oldFolder) else { return true }
        guard let store = AppServices.captureStore else { return settings.setSaveFolder(newFolder) }
        do {
            try Paths.ensureDirectory(newFolder)
        } catch {
            return settings.setSaveFolder(newFolder)   // reports the error in Settings
        }
        switchingFolder = true
        defer { switchingFolder = false }
        stopSyncs()

        var moved: [(id: UUID, relativePath: String)] = []
        var movedNotes: Set<UUID> = []
        if move, let captures = try? await store.liveCaptures() {
            let started = Date()
            let result = await Task.detached(priority: .userInitiated) {
                FolderMover.move(captures, saveFolder: oldFolder, to: newFolder, progress: progress)
            }.value
            moved = result.moved
            movedNotes = result.movedNotes
            Self.log.notice("Moved \(result.moved.count) captures in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(result.failed.count) stayed where they were")
        }
        do {
            try await store.switchSaveFolder(from: Capture.rootPath(oldFolder), to: Capture.rootPath(newFolder), moved: moved,
                                         movedNotes: movedNotes)
        } catch {
            Self.log.error("Could not record the folder change: \(error.logSummary, privacy: .public)")
        }
        let ok = settings.setSaveFolder(newFolder)
        await startSyncs(store: store)
        return ok
    }

    // MARK: Syncs

    /// Launch rescan of every capture folder first (catches changes made while Kappe was not running), then FSEvents.
    @discardableResult
    private func startSyncs(store: CaptureStore) async -> [Task<Void, Never>] {
        let saveFolder = Settings.shared.saveFolder
        let others = ((try? await store.otherRoots()) ?? []).filter { $0 != Capture.rootPath(saveFolder) }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // After the await: of two overlapping calls, the later one replaces the earlier one's watchers.
        stopSyncs()
        let all = [saveFolder] + others
        let recognition = recognition
        let onNewText: @Sendable () -> Void = { Task { await recognition?.kick() } }
        var rescans: [Task<Void, Never>] = []
        for folder in all {
            let sync = FolderSync(store: store, folder: folder, isSaveFolder: Capture.rootPath(folder) == Capture.rootPath(saveFolder),
                                  excluding: all, onNewText: onNewText)
            syncs.append(sync)
            rescans.append(Task {
                do {
                    let summary = try await sync.fullRescan()
                    LibraryHealth.shared.folder(folder, readable: !summary.unreadable)
                } catch {
                    Self.log.error("Rescan failed: \(error.logSummary, privacy: .public)")
                }
            })
            watchers.append(FolderWatcher(folder: folder) { paths in
                Task {
                    do {
                        if let paths { try await sync.handle(paths: paths) } else { try await sync.fullRescan() }
                    } catch {
                        Self.log.error("Folder sync failed: \(error.logSummary, privacy: .public)")
                    }
                }
            })
        }
        return rescans
    }

    /// The banner's "Try again": every folder is read again.
    func rescanAll() {
        guard let store = AppServices.captureStore else { return }
        Task { await startSyncs(store: store) }
    }

    private func stopSyncs() {
        watchers.forEach { $0.stop() }
        watchers = []
        syncs = []
    }

    private func observeSettings() {
        withObservationTracking {
            _ = Settings.shared.recognizeText
            _ = Settings.shared.saveFolder
        } onChange: {
            Task { @MainActor in
                let services = LibraryServices.shared
                services.apply()
                services.observeSettings()
            }
        }
    }

    private func apply() {
        let settings = Settings.shared
        if let recognition {
            let enabled = settings.recognizeText, folder = settings.saveFolder
            Task {
                await recognition.setFolder(folder)
                await recognition.setEnabled(enabled)
            }
        }
        // A folder change made elsewhere than changeSaveFolder (none today) still gets synced.
        if !switchingFolder, let store = AppServices.captureStore,
           syncs.first(where: { $0.rowRoot == nil }).map({ Capture.rootPath($0.folder) }) != Capture.rootPath(settings.saveFolder) {
            Task { await startSyncs(store: store) }
        }
    }
}

/// Capture folders the last rescan could not read. The Library shows a notice for them; their captures
/// are kept (never marked deleted) until the folder can be read again.
@MainActor
@Observable
final class LibraryHealth {
    static let shared = LibraryHealth()
    private(set) var unreadableFolders: [URL] = []

    func folder(_ url: URL, readable: Bool) {
        let known = unreadableFolders.contains { Capture.rootPath($0) == Capture.rootPath(url) }
        if readable, known {
            unreadableFolders.removeAll { Capture.rootPath($0) == Capture.rootPath(url) }
        } else if !readable, !known {
            unreadableFolders.append(url)
        }
    }
}
