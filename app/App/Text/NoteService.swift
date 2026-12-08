// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCapture
import KappeCore
import KappeLibrary
import KappeVision
import OSLog

/// Text (Phase 11): Keep as text, the note files, and opening a note in the Library's Text view.
/// Notes are Markdown files next to their capture's image (docs/02-architecture.md, Text notes).
@MainActor
final class NoteService {
    static let shared = NoteService()
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "text")

    private var saveFolder: URL { Settings.shared.saveFolder }

    // MARK: Keep as text

    /// Keep as text on any capture: its recognised text (read now when recognition is still pending)
    /// becomes its note. A capture that already has a note opens it instead.
    func keepAsText(_ id: UUID, screen: NSScreen?) {
        guard let store = AppServices.captureStore else { return }
        Task {
            guard let capture = try? await store.capture(id: id) else { return }
            if let existing = try? await store.note(forCapture: id) {
                open(existing.id)
                return
            }
            guard let text = await recognizedText(of: capture, store: store),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                CaptureToast.shared.show(.info("No text found", detail: nil), on: screen)
                return
            }
            await keep(text: text, capture: capture, store: store, screen: screen)
        }
    }

    /// Keep as text on the Grab text result: the region is saved as a capture the usual way, its
    /// recognised text recorded, then the note is written next to it.
    func keepGrabbedText(_ text: String, image: CGImage, scale: Double, source: SourceApp?, screen: NSScreen?) {
        guard let store = AppServices.captureStore else { return }
        let settings = Settings.shared
        let saver = CaptureSaver(fileStore: FileStore(folder: settings.saveFolder), captureStore: store)
        let frozen = FrozenImage(image), format = settings.fileFormat, onShelf = settings.showOnShelf
        Task {
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    try await saver.save(frozen, scale: scale, format: format, source: source, capturedAt: Date(), onShelf: onShelf)
                }.value
                // The text was just read from these pixels: no second recognition.
                do {
                    try await store.setRecognizedText(id: saved.capture.id, text)
                } catch {
                    Self.log.error("Grabbed text: could not store the text: \(error.logSummary, privacy: .public)")
                }
                if onShelf { ShelfController.shared.captureSaved(displayID: screen?.displayID) }
                AutomaticNames.shared.captureSaved(saved.capture.id, displayID: screen?.displayID)
                await keep(text: text, capture: saved.capture, store: store, screen: screen)
            } catch {
                Self.log.error("Keep as text: saving the capture failed: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.show(.failed("Couldn’t keep the text"), on: screen)
            }
        }
    }

    private func keep(text: String, capture: Capture, store: CaptureStore, screen: NSScreen?) async {
        do {
            let outcome = try await NoteWriter.keep(text: text, capture: capture, saveFolder: saveFolder, store: store)
            switch outcome {
            case let .created(note):
                CaptureToast.shared.show(.keptAsText(title: note.title), on: screen)
                NoteCleanupService.shared.noteKept(note.id)
            case let .existing(note):
                open(note.id)
            }
        } catch {
            Self.log.error("Keep as text failed: \(error.logSummary, privacy: .public)")
            CaptureToast.shared.show(.failed("Couldn’t keep the text"), on: screen)
        }
    }

    /// The capture's recognised text; recognised now (and stored) when it is still pending.
    private func recognizedText(of capture: Capture, store: CaptureStore) async -> String? {
        if let text = try? await store.text(for: capture.id), capture.textStatus == .done || !text.isEmpty { return text }
        let url = capture.fileURL(saveFolder: saveFolder)
        let read = await Task.detached(priority: .userInitiated) { try? TextRecognizer.recognize(fileAt: url) }.value
        guard let read else { return nil }
        do {
            try await store.setRecognizedText(id: capture.id, read)
        } catch {
            Self.log.error("Keep as text: could not store the recognised text: \(error.logSummary, privacy: .public)")
        }
        return read
    }

    // MARK: Notes

    func save(_ id: UUID, body: String) async {
        guard let store = AppServices.captureStore, let note = try? await store.note(id: id), note.deletedAt == nil else { return }
        do {
            try await NoteWriter.save(note, body: body, saveFolder: saveFolder, store: store)
        } catch {
            Self.log.error("Saving note failed: \(error.logSummary, privacy: .public)")
            CaptureToast.shared.problem("Couldn’t save the note", error)
        }
    }

    func trash(_ id: UUID) {
        guard let store = AppServices.captureStore else { return }
        Task {
            guard let note = try? await store.note(id: id) else { return }
            do {
                try await NoteWriter.trash(note, saveFolder: saveFolder, store: store)
            } catch {
                Self.log.error("Moving note to the Trash failed: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.problem("Couldn’t move the note to the Trash", error)
            }
        }
    }

    func fileURL(_ note: Note) -> URL { note.fileURL(saveFolder: saveFolder) }

    /// Shows the note in the Library's Text view.
    func open(_ id: UUID) {
        LibraryWindowController.shared.showNote(id)
    }
}
