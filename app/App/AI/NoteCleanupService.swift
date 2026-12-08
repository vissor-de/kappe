// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeIntelligence
import KappeLibrary
import OSLog

/// Apple Intelligence clean-up of Text notes (Phase 11 step 2): wires KappeIntelligence's NoteCleanupQueue
/// into the app.
///
/// - Runs while Apple Intelligence is available and "Automatic names" is on: the Intelligence settings
///   (Settings-intelligence-ready-light.png) have no switch of their own for Text.
/// - After Keep as text the note is written with the plain text at once, then replaced by the cleaned
///   version, unless it was edited meanwhile (in the editor, or still waiting to be saved).
/// - The backfill cleans older unedited notes with the power rule of automatic names.
/// - "Clean Up with Apple Intelligence" (the Text view's note menu) cleans any note; the editor applies
///   the result as one undo step.
@MainActor
final class NoteCleanupService {
    static let shared = NoteCleanupService()
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")

    private(set) var queue: NoteCleanupQueue?

    /// The action is shown only while Apple Intelligence is available.
    var isAvailable: Bool { IntelligenceService.shared.isAvailable }

    func start() {
        guard let store = AppServices.captureStore else { return }
        let queue = NoteCleanupQueue(
            store: store, model: SystemNoteCleanupModel(), folder: Settings.shared.saveFolder,
            isEnabled: { await MainActor.run { Settings.shared.automaticNames && IntelligenceService.shared.isAvailable } },
            backfillAllowed: {
                let power = PowerState.current()
                let overlay = await MainActor.run { CaptureCoordinator.shared.isOverlayOpen }
                return BackfillPolicy.allows(power: power, overlayOpen: overlay)
            },
            apply: { note, original, cleaned in
                await NoteCleanupService.shared.apply(note, original: original, cleaned: cleaned)
            })
        self.queue = queue
        IntelligenceService.shared.onChange { _ in NoteCleanupService.shared.kick() }
        observeSettings()
        if IntelligenceService.shared.isAvailable {
            Task.detached(priority: .utility) {
                let waiting = (try? await store.countNotesNeedingCleanup()) ?? 0
                if waiting > 0 { NoteCleanupService.log.notice("Text clean-up: \(waiting) note(s) with plain text") }
            }
        }
        kick()
    }

    func kick() {
        guard let queue else { return }
        Task { await queue.kick() }
    }

    /// Keep as text wrote `id` with the plain text.
    func noteKept(_ id: UUID) {
        guard let queue else { return }
        Task { await queue.noteKept(id) }
    }

    /// Writes the cleaned note unless it was edited since Keep as text (typing not saved yet counts).
    private func apply(_ note: Note, original: String, cleaned: CleanedNote) async -> Bool {
        let library = LibraryWindowController.shared
        if library.noteAutosave.pending?.id == note.id { return false }
        guard let store = AppServices.captureStore else { return false }
        do {
            return try await NoteWriter.applyCleanup(note, original: original, title: cleaned.title, body: cleaned.body,
                                                     saveFolder: Settings.shared.saveFolder, store: store)
        } catch {
            Self.log.error("Writing the cleaned note failed: \(error.logSummary, privacy: .public)")
            return false
        }
    }

    // MARK: Action

    /// "Clean Up with Apple Intelligence" on any note: the current text (with typing not saved yet) is
    /// cleaned and handed to the editor as one undo step.
    func cleanUp(_ id: UUID) {
        let library = LibraryWindowController.shared
        let notes = library.notes
        guard isAvailable, let queue, let store = AppServices.captureStore, !notes.cleaning.contains(id) else { return }
        notes.cleaning.insert(id)
        library.selectNote(id)
        let pending = library.noteAutosave.pending
        Task {
            defer { notes.cleaning.remove(id) }
            guard let note = try? await store.note(id: id), note.deletedAt == nil else { return }
            let text: String
            if let pending, pending.id == id {
                text = pending.body
            } else {
                guard let body = try? await store.noteBody(id: id) else { return }
                text = body
            }
            do {
                let cleaned = try await queue.cleanNow(note, text: text)
                library.selectNote(id)
                notes.replacement = NoteReplacement(id: id, body: cleaned.body)
                Self.log.info("Cleaned up note \(note.relativePath, privacy: .private) on request")
            } catch {
                Self.log.error("Clean-up of \(note.relativePath, privacy: .private) on request kept the text: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.show(.error("Couldn’t clean up this note"), on: NSApp.keyWindow?.screen)
            }
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = Settings.shared.automaticNames
            _ = Settings.shared.saveFolder
        } onChange: {
            Task { @MainActor in
                let service = NoteCleanupService.shared
                if let queue = service.queue {
                    let folder = Settings.shared.saveFolder
                    Task {
                        await queue.setFolder(folder)
                        await queue.kick()
                    }
                }
                service.observeSettings()
            }
        }
    }
}
