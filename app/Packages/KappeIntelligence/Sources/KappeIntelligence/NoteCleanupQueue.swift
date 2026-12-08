// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
import OSLog

/// Cleans Text notes with Apple Intelligence, one at a time at utility priority, 30 s at most each.
///
/// - A note just kept (`noteKept`) goes first, while the clean-up is enabled.
/// - Then the backfill: notes never cleaned and never edited, newest first, only while
///   `backfillAllowed` (the power rule of automatic names); checked again every minute while held.
/// - The cleaned note is handed to `apply`, which writes it only if the note is still unedited.
/// - `cleanNow` is the "Clean up with Apple Intelligence" action: any note, edited or not, the result
///   returned to the caller (the editor applies it as one undo step). It waits for the note in progress.
/// - A failure (error, timeout, rejected by the word check) is logged and the note keeps its plain text;
///   the backfill does not try it again until the next launch.
public actor NoteCleanupQueue {
    /// Writes a cleaned note if `note` is still as it was (`original` its body). Returns whether it wrote.
    public typealias Apply = @Sendable (_ note: Note, _ original: String, _ cleaned: CleanedNote) async -> Bool

    private let store: CaptureStore
    private let model: any NoteCleanupModel
    private let timeout: Duration
    private let retryDelay: Duration
    private var folder: URL
    private let isEnabled: @Sendable () async -> Bool
    private let backfillAllowed: @Sendable () async -> Bool
    private let apply: Apply
    private let log = Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")

    private var fresh: [UUID] = []
    private var failed: Set<UUID> = []
    private var worker: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    /// One model call at a time: the worker and `cleanNow` take turns.
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(store: CaptureStore, model: any NoteCleanupModel, folder: URL,
                timeout: Duration = NoteCleaner.timeout, retryDelay: Duration = .seconds(60),
                isEnabled: @escaping @Sendable () async -> Bool,
                backfillAllowed: @escaping @Sendable () async -> Bool,
                apply: @escaping Apply) {
        self.store = store
        self.model = model
        self.folder = folder
        self.timeout = timeout
        self.retryDelay = retryDelay
        self.isEnabled = isEnabled
        self.backfillAllowed = backfillAllowed
        self.apply = apply
    }

    public func setFolder(_ folder: URL) { self.folder = folder }

    /// Keep as text wrote a note with plain text: clean it next.
    public func noteKept(_ id: UUID) {
        fresh.removeAll { $0 == id }
        fresh.append(id)
        kick()
    }

    public func kick() {
        guard worker == nil else { return }
        retry?.cancel()
        retry = nil
        worker = Task.detached(priority: .utility) { [weak self] in
            await self?.drain()
        }
    }

    /// Waits until the queue is idle (tests).
    public func idle() async {
        while let worker { await worker.value }
    }

    public var failures: Set<UUID> { failed }

    /// The action: cleans `text` (the note's current text) and returns the result without writing it.
    public func cleanNow(_ note: Note, text: String) async throws -> CleanedNote {
        await acquire()
        defer { release() }
        return try await run(note, text: text)
    }

    // MARK: Worker

    private func drain() async {
        while !Task.isCancelled {
            guard await isEnabled() else { break }
            if let id = fresh.popLast() {
                guard !failed.contains(id), (try? await store.needsCleanup(id: id)) == true,
                      let note = try? await store.note(id: id) else { continue }
                await process(note, fresh: true)
                continue
            }
            guard await backfillAllowed() else {
                scheduleRetry()
                break
            }
            guard let note = try? await store.nextNoteNeedingCleanup(excluding: failed) else { break }
            await process(note, fresh: false)
        }
        worker = nil
        if !fresh.isEmpty, !Task.isCancelled, await isEnabled() { kick() }
    }

    private func scheduleRetry() {
        let delay = retryDelay
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.kick()
        }
    }

    private func process(_ note: Note, fresh: Bool) async {
        await acquire()
        defer { release() }
        guard let text = try? await store.noteBody(id: note.id) else {
            failed.insert(note.id)
            return
        }
        let started = ContinuousClock.now
        do {
            let cleaned = try await run(note, text: text)
            let wrote = await apply(note, text, cleaned)
            let ms = Int(NamingQueue.seconds(ContinuousClock.now - started) * 1000)
            if wrote {
                log.info("Cleaned up note \(note.relativePath, privacy: .private) in \(ms) ms (\(fresh ? "new" : "backfill", privacy: .public))")
            } else {
                failed.insert(note.id)
                log.info("Clean-up of \(note.relativePath, privacy: .private) not written: the note was edited meanwhile")
            }
        } catch {
            failed.insert(note.id)
            let ms = Int(NamingQueue.seconds(ContinuousClock.now - started) * 1000)
            log.error("Clean-up of \(note.relativePath, privacy: .private) kept the plain text after \(ms) ms: \(error.logSummary, privacy: .public)")
        }
    }

    /// The model call with the source image (when the model reads images) and app name.
    private func run(_ note: Note, text: String) async throws -> CleanedNote {
        var appName: String?
        var image: CGImageBox?
        if let captureID = note.captureID, let capture = try? await store.capture(id: captureID) {
            appName = capture.sourceAppName
            if model.readsImages {
                let url = capture.fileURL(saveFolder: folder)
                image = CGImageBox(NamingPrompt.image(at: url))
            }
        }
        let input = NoteCleanupInput(text: text, appName: appName, image: image?.image)
        return try await NoteCleaner.clean(input, model: model, timeout: timeout)
    }

    // MARK: One at a time

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// CGImage across an actor hop (it is immutable).
struct CGImageBox: @unchecked Sendable {
    let image: CGImage?
    init(_ image: CGImage?) { self.image = image }
}
