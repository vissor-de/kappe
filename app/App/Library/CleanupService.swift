// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import OSLog

/// Runs the auto cleanup (KappeCore.AutoCleanup): after the launch rescan, then once a day while Kappe
/// runs, in the background. Captures open in the editor or pinned are passed as kept; captures on the
/// Shelf, starred, or with an edited Text note are left out by the cleanup itself.
@MainActor
final class CleanupService {
    static let shared = CleanupService()
    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "cleanup")

    private var daily: Task<Void, Never>?
    private var running = false
    /// What Leaving soon leaves out besides starred and Shelf captures, as last read.
    private(set) var kept: Set<UUID> = []

    /// Captures open in the editor or pinned right now.
    var openIDs: Set<UUID> { Set(EditorWindowController.open.keys).union(PinController.shared.pinnedIDs) }

    func start() {
        guard daily == nil else { return }
        daily = Task { [weak self] in
            while !Task.isCancelled {
                await self?.run()
                try? await Task.sleep(for: AutoCleanup.interval)
            }
        }
    }

    /// Reads the captures with an edited note again (the Library's Leaving soon uses them).
    func refreshKept() async {
        var ids = openIDs
        if let store = AppServices.captureStore {
            do {
                ids.formUnion(try await store.capturesWithEditedNotes())
                ids.formUnion(try await store.foundInFolder())
            } catch {
                Self.log.error("Leaving soon: could not read edited notes: \(error.logSummary, privacy: .public)")
            }
        }
        kept = ids
    }

    func run() async {
        guard !running, let store = AppServices.captureStore else { return }
        let settings = Settings.shared
        let rule = settings.cleanupRule
        guard rule.enabled else {
            Self.log.notice("Cleanup is off")
            return
        }
        running = true
        defer { running = false }
        let folder = settings.saveFolder
        let kept = openIDs
        let started = ContinuousClock.now
        let cleanup = AutoCleanup(store: store, safety: CleanupGuard())
        do {
            let report = try await Task.detached(priority: .utility) {
                try await cleanup.run(rule: rule, saveFolder: folder, kept: kept)
            }.value
            if report.skipped != nil { return }   // logged by AutoCleanup
            let ms = CaptureCoordinator.ms(ContinuousClock.now - started)
            Self.log.notice("""
                Cleanup (\(rule.afterDays) days): \(report.captures) captures, \(report.notes) notes, \(report.editFiles) editor files \
                moved to the Trash in \(report.batches) batches, \(ms) ms; \(report.trashUnavailable) skipped (no Trash on the volume), \
                \(report.failed) failed
                """)
            if report.captures > 0 { await refreshKept() }
        } catch {
            Self.log.error("Cleanup failed: \(error.logSummary, privacy: .public)")
        }
    }
}
