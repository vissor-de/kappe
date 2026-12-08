// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import Observation
import OSLog

/// Writes Text notes: the .md file next to the capture's image first, then the index row.
/// One note per capture: keeping a capture that has one returns that note instead of making another.
public enum NoteWriter {
    public enum Outcome: Equatable, Sendable {
        case created(Note)
        /// The capture already had a note (or a .md file beside its image, now indexed).
        case existing(Note)

        public var note: Note {
            switch self {
            case let .created(note), let .existing(note): note
            }
        }
    }

    public enum WriteError: Error, Equatable {
        case notUTF8(String)
    }

    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "text")

    /// The folder a capture (and so its note) lives in.
    static func rootFolder(root: String?, saveFolder: URL) -> URL {
        root.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? saveFolder
    }

    /// Keep as text: `text` becomes the body of the capture's note.
    public static func keep(text: String, capture: Capture, saveFolder: URL, store: CaptureStore,
                            now: Date = Date()) async throws -> Outcome {
        if let existing = try await store.note(forCapture: capture.id) { return .existing(existing) }
        let relativePath = NoteFile.relativePath(forImage: capture.relativePath)
        let url = rootFolder(root: capture.root, saveFolder: saveFolder).appendingPathComponent(relativePath)
        let fm = FileManager.default
        // A .md file is already there (written outside Kappe, or the index lost it): it is the note.
        // Kappe never overwrites a file it did not index.
        if fm.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                throw WriteError.notUTF8(relativePath)
            }
            let parsed = NoteFile.parse(text)
            let stats = Self.stats(url)
            let note = Note(captureID: capture.id, relativePath: relativePath, root: capture.root, title: NoteFile.title(of: parsed.body),
                            createdAt: parsed.meta.created ?? now, modifiedAt: now, fileSize: stats.size, fileMtime: stats.mtime)
            try await store.insertNote(note, body: parsed.body)
            return .existing(note)
        }
        let body = Self.clean(text)
        let title = NoteFile.title(of: body)
        let meta = NoteFile.Meta(capture: capture.id, app: capture.sourceAppName, created: now, title: title)
        try Data(NoteFile.format(body: body, meta: meta).utf8).write(to: url, options: .atomic)
        let stats = Self.stats(url)
        let note = Note(captureID: capture.id, relativePath: relativePath, root: capture.root, title: title, createdAt: now,
                        modifiedAt: now, fileSize: stats.size, fileMtime: stats.mtime)
        do {
            try await store.insertNote(note, body: body)
        } catch {
            try? fm.removeItem(at: url)   // keep file and index in step
            throw error
        }
        log.notice("Kept as text: \(relativePath, privacy: .private)")
        return .created(note)
    }

    /// The editor's text: the file is written again (front matter kept, its title in step with the body),
    /// then the index. Returns the updated row.
    @discardableResult
    public static func save(_ note: Note, body: String, saveFolder: URL, store: CaptureStore, now: Date = Date(),
                            aiCleaned: Bool? = nil) async throws -> Note {
        let url = note.fileURL(saveFolder: saveFolder)
        var meta = NoteFile.Meta(capture: note.captureID, created: note.createdAt)
        if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
            let old = NoteFile.parse(text).meta
            meta.app = old.app
            meta.created = old.created ?? note.createdAt
            meta.capture = old.capture ?? note.captureID
        }
        let title = NoteFile.title(of: body)
        meta.title = title
        try Data(NoteFile.format(body: body, meta: meta).utf8).write(to: url, options: .atomic)
        let stats = Self.stats(url)
        try await store.updateNote(id: note.id, title: title, body: body, modifiedAt: now, size: stats.size, mtime: stats.mtime,
                                   aiCleaned: aiCleaned)
        var updated = note
        if let aiCleaned { updated.aiCleaned = aiCleaned }
        updated.title = title
        updated.modifiedAt = now
        updated.fileSize = stats.size
        updated.fileMtime = stats.mtime
        return updated
    }

    /// The Apple Intelligence clean-up after Keep as text: `cleaned` replaces the note only while it is
    /// exactly as Keep as text wrote it. Not written when the index says it was edited (or cleaned, or
    /// deleted) since, when its text is no longer `original`, or when its file was changed outside Kappe.
    /// Returns whether it wrote. The title goes into the front matter and the first heading.
    public static func applyCleanup(_ note: Note, original: String, title: String, body: String, saveFolder: URL,
                                    store: CaptureStore, now: Date = Date()) async throws -> Bool {
        guard let current = try await store.note(id: note.id), current.deletedAt == nil, !current.aiCleaned,
              current.modifiedAt == note.modifiedAt, current.modifiedAt == current.createdAt,
              try await store.noteBody(id: note.id) == original else { return false }
        let url = current.fileURL(saveFolder: saveFolder)
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8),
              NoteFile.parse(text).body == original else { return false }
        let saved = try await save(current, body: body, saveFolder: saveFolder, store: store, now: now, aiCleaned: true)
        if saved.title != title { log.notice("Cleaned note title from its body: \(saved.title, privacy: .private)") }
        return true
    }

    /// Delete: the .md file goes to the Trash; the capture stays.
    public static func trash(_ note: Note, saveFolder: URL, store: CaptureStore) async throws {
        let url = note.fileURL(saveFolder: saveFolder)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        try await store.markNoteDeleted(id: note.id)
        log.notice("Note moved to the Trash: \(note.relativePath, privacy: .private)")
    }

    /// Recognised text as a note body: lines kept, trailing white space and blank runs trimmed.
    public static func clean(_ text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { line -> String in
                var l = line
                while l.last?.isWhitespace == true { l.removeLast() }
                return l
            }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        var out: [String] = []
        for line in lines where !(line.isEmpty && out.last?.isEmpty == true) { out.append(line) }
        return out.joined(separator: "\n")
    }

    static func stats(_ url: URL) -> (size: Int64?, mtime: Double?) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attributes?[.size] as? NSNumber)?.int64Value, (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970)
    }
}

/// Saves the note being edited 500 ms after typing stops, and at once when leaving it (`flush`).
@MainActor
public final class NoteAutosave {
    public static let delay: Duration = .milliseconds(500)

    private let delay: Duration
    private let save: @MainActor (UUID, String) async -> Void
    private var task: Task<Void, Never>?
    /// The edit not saved yet.
    public private(set) var pending: (id: UUID, body: String)?

    public init(delay: Duration = NoteAutosave.delay, save: @escaping @MainActor (UUID, String) async -> Void) {
        self.delay = delay
        self.save = save
    }

    /// The text changed: saved after `delay` without further changes. A change to another note first
    /// saves the one before.
    public func changed(id: UUID, body: String) {
        if let pending, pending.id != id {
            let previous = pending
            Task { await save(previous.id, previous.body) }
        }
        pending = (id, body)
        task?.cancel()
        let delay = delay
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// Saves what is pending now (leaving the note, closing the window).
    public func flush() async {
        task?.cancel()
        task = nil
        guard let pending else { return }
        self.pending = nil
        await save(pending.id, pending.body)
    }
}

public struct NoteReplacement: Equatable, Sendable {
    public let id: UUID
    public let body: String
    public let token: UUID
    public init(id: UUID, body: String, token: UUID = UUID()) {
        self.id = id
        self.body = body
        self.token = token
    }
}

/// The Library's Text view (Text-light.png): every note, newest first, the search within notes and the
/// selected note. Kept current by a database observation.
@MainActor
@Observable
public final class NotesModel {
    public private(set) var notes: [NoteSummary] = []
    public private(set) var loaded = false
    /// What the list shows: every note, or the search results.
    public private(set) var visible: [NoteSummary] = []
    public var selectedID: UUID?
    /// "Search text": filters the list 150 ms after typing stops.
    public var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    public private(set) var hits: [NoteHit]?
    /// Text the editor should put in place of the note's text as one undo step (Clean up with Apple
    /// Intelligence). `token` tells repeated replacements apart.
    public var replacement: NoteReplacement?
    /// Notes the clean-up action is working on.
    public var cleaning: Set<UUID> = []

    @ObservationIgnored public let store: CaptureStore?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "pro.kappe.Kappe", category: "text")

    public init(store: CaptureStore?) {
        self.store = store
    }

    public var count: Int { notes.count }
    public var selected: NoteSummary? { selectedID.flatMap { id in notes.first { $0.id == id } } }

    public func startObserving() {
        guard observation == nil, let store else {
            loaded = true
            return
        }
        observation = Task { [weak self] in
            do {
                for try await rows in store.observeNotes() { self?.apply(rows) }
            } catch {
                self?.log.error("Notes observation ended: \(error.logSummary, privacy: .public)")
            }
        }
    }

    public func stopObserving() {
        observation?.cancel()
        observation = nil
    }

    /// New rows from the database (also used by tests).
    public func apply(_ rows: [NoteSummary]) {
        notes = rows
        loaded = true
        if !query.isEmpty { scheduleSearch(delay: .zero) }
        recompute()
    }

    private func recompute() {
        if let hits {
            let byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            visible = hits.compactMap { byID[$0.id] }
        } else {
            visible = notes
        }
        // The list always shows a note when it has one (Text-light.png has the first selected).
        if selectedID.map({ id in visible.contains { $0.id == id } }) != true { selectedID = visible.first?.id }
    }

    /// Shows `id` (Keep as text on a capture that already has a note): the search is cleared if it hides it.
    public func reveal(_ id: UUID) {
        if !visible.contains(where: { $0.id == id }), !query.isEmpty { query = "" ; hits = nil; recompute() }
        selectedID = id
    }

    private func scheduleSearch(delay: Duration = LibraryModel.searchDelay) {
        searchTask?.cancel()
        let text = query
        guard FTSQuery.make(text) != nil else {
            if hits != nil {
                hits = nil
                recompute()
            }
            return
        }
        searchTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            let found = (try? await self.store?.searchNotes(text)) ?? []
            guard !Task.isCancelled, self.query == text else { return }
            self.hits = found
            self.recompute()
        }
    }

    /// Waits for a pending search (tests).
    public func searchSettled() async { await searchTask?.value }

    public func body(for id: UUID) async -> String? {
        try? await store?.noteBody(id: id)
    }
}
