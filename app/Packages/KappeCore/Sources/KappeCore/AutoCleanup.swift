// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import OSLog

// Auto cleanup (Phase 13, docs/01-product-brief.md "Defaults": on, 30 days, to the Trash).
// Unstarred captures older than the chosen age go to the Trash with their Text note and their editor
// original and annotations. Nothing is ever deleted permanently: a file that cannot go to the Trash
// stays where it is. Rows are marked deleted, so a file put back from the Trash comes back through the
// folder sync like any other.

/// Which captures the cleanup takes, and which the Library shows as Leaving soon.
public struct CleanupRule: Sendable, Equatable {
    /// Leaving soon: captures the cleanup takes within this many days.
    public static let warningDays = 7
    public static let defaultDays = 30
    public static let dayOptions = [7, 30, 90]
    public static let secondsPerDay = 86_400.0

    public var enabled: Bool
    public var afterDays: Int

    public init(enabled: Bool, afterDays: Int) {
        self.enabled = enabled
        self.afterDays = afterDays
    }

    /// Captures created before this moment are due now.
    public func trashCutoff(now: Date) -> Date {
        now.addingTimeInterval(-Double(max(0, afterDays)) * Self.secondsPerDay)
    }

    /// Captures created before this moment are due within `warningDays`.
    public func leavingSoonCutoff(now: Date) -> Date {
        now.addingTimeInterval(-Double(max(0, afterDays - Self.warningDays)) * Self.secondsPerDay)
    }

    /// Whether the cleanup may ever take the capture: not deleted, not starred, not on the Shelf, and not
    /// in `kept` (open in the editor, pinned, or with a Text note the user edited).
    public func mayTake(_ capture: Capture, kept: Set<UUID>) -> Bool {
        enabled && capture.deletedAt == nil && !capture.starred && !capture.onShelf && !kept.contains(capture.id)
    }

    public func isDue(_ capture: Capture, kept: Set<UUID>, now: Date) -> Bool {
        mayTake(capture, kept: kept) && capture.createdAt < trashCutoff(now: now)
    }

    /// Leaving soon: the cleanup takes it within the next 7 days.
    public func leavesSoon(_ capture: Capture, kept: Set<UUID>, now: Date) -> Bool {
        mayTake(capture, kept: kept) && capture.createdAt < leavingSoonCutoff(now: now)
    }
}

/// Where the editor keeps a capture's untouched original and its annotations (KappeEditor.EditStorage
/// uses the same layout): Application Support/Kappe/originals/<id>.<ext> and edits/<id>.json.
public struct EditFiles: Sendable {
    public let base: URL
    public static let originalExtensions = ["png", "jpg", "jpeg", "heic"]

    public init(base: URL = Paths.applicationSupport) { self.base = base }

    public func files(for id: UUID) -> [URL] {
        let key = Capture.key(id)
        let originals = base.appendingPathComponent("originals", isDirectory: true)
        return Self.originalExtensions.map { originals.appendingPathComponent(key + "." + $0) }
            + [base.appendingPathComponent("edits", isDirectory: true).appendingPathComponent(key + ".json")]
    }
}

/// Moves a file to the Trash. Never deletes.
public protocol Trash: Sendable {
    func trash(_ url: URL) throws
}

/// The system Trash (FileManager.trashItem). A volume without a Trash throws.
public struct SystemTrash: Trash {
    public init() {}
    public func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// The error a volume without a Trash gives.
    public static func isUnavailable(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain && ns.code == NSFeatureUnsupportedError
    }
}

public struct CleanupReport: Sendable, Equatable {
    /// Captures moved to the Trash (their rows marked deleted).
    public var captures = 0
    public var notes = 0
    /// Originals and annotation files from Application Support.
    public var editFiles = 0
    /// Files left where they are because their volume has no Trash.
    public var trashUnavailable = 0
    /// Files that could not go to the Trash for another reason (left where they are).
    public var failed = 0
    /// Captures left alone because their folder could not be reached (an unplugged drive).
    public var unreachable = 0
    public var batches = 0
    /// The run did not happen (CleanupGuard): why.
    public var skipped: CleanupGuard.Reason?

    public init() {}
}

public struct AutoCleanup: Sendable {
    public static let batchSize = 200
    public static let interval: Duration = .seconds(24 * 60 * 60)

    let store: CaptureStore
    let editFiles: EditFiles
    let trash: any Trash
    let log = Logger(subsystem: "pro.kappe.Kappe", category: "cleanup")

    let safety: CleanupGuard?

    /// `safety`: the clock and size check; nil runs without it (tests of the cleanup itself).
    public init(store: CaptureStore, editFiles: EditFiles = EditFiles(), trash: any Trash = SystemTrash(),
                safety: CleanupGuard? = nil) {
        self.store = store
        self.editFiles = editFiles
        self.trash = trash
        self.safety = safety
    }

    /// One pass: every due capture, in batches of 200, oldest first. `kept`: captures open in the editor
    /// or pinned (captures with an edited note are kept by the query itself).
    public func run(rule: CleanupRule, saveFolder: URL, kept: Set<UUID> = [], now: Date = Date()) async throws -> CleanupReport {
        var report = CleanupReport()
        guard rule.enabled else { return report }
        let cutoff = rule.trashCutoff(now: now)
        if let safety {
            let counts = try await store.cleanupCounts(createdBefore: cutoff, excluding: kept)
            if case let .skip(reason) = safety.check(now: now, newestCreated: counts.newest, due: counts.due, unstarred: counts.unstarred) {
                log.notice("Cleanup skipped: \(reason.description, privacy: .public)")
                report.skipped = reason
                return report
            }
        }
        var skip = kept
        while true {
            let batch = try await store.cleanupCandidates(createdBefore: cutoff, excluding: skip, limit: Self.batchSize)
            guard !batch.isEmpty else { break }
            report.batches += 1
            for capture in batch where rule.isDue(capture, kept: kept, now: now) {
                if !(await take(capture, saveFolder: saveFolder, now: now, report: &report)) { skip.insert(capture.id) }
            }
            if Task.isCancelled { break }
        }
        return report
    }

    /// Trashes the capture's file, then its note and editor files; marks the rows deleted.
    /// Returns false when the capture's own file stayed (nothing else is touched then).
    private func take(_ capture: Capture, saveFolder: URL, now: Date, report: inout CleanupReport) async -> Bool {
        // A capture folder that is not there (an unplugged drive) is left alone: its files are not "gone",
        // and the editor files in Application Support must not follow them to the Trash.
        let root = capture.root.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? saveFolder
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            report.unreachable += 1
            return false
        }
        let image = capture.fileURL(saveFolder: saveFolder)
        guard moveToTrash(image, report: &report) else { return false }
        var noteID: UUID?
        if let note = try? await store.note(forCapture: capture.id) {
            if moveToTrash(note.fileURL(saveFolder: saveFolder), report: &report) {
                noteID = note.id
                report.notes += 1
            }
        }
        for file in editFiles.files(for: capture.id) where FileManager.default.fileExists(atPath: file.path) {
            if moveToTrash(file, report: &report) { report.editFiles += 1 }
        }
        do {
            try await store.markCleanedUp(captureID: capture.id, noteID: noteID, at: now)
            report.captures += 1
        } catch {
            // Skipped for this run (the next one marks it): without that, the same row came back forever.
            log.error("Cleanup: could not mark \(capture.id, privacy: .public) deleted: \(error.logSummary, privacy: .public)")
            return false
        }
        return true
    }

    /// True when the file is in the Trash or was already gone.
    private func moveToTrash(_ url: URL, report: inout CleanupReport) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try trash.trash(url)
            return true
        } catch {
            if SystemTrash.isUnavailable(error) {
                report.trashUnavailable += 1
                log.error("Cleanup skipped \(url.path, privacy: .private): its volume has no Trash; the file stays")
            } else {
                report.failed += 1
                log.error("Cleanup could not move \(url.path, privacy: .private) to the Trash: \(error.logSummary, privacy: .public)")
            }
            return false
        }
    }
}

// MARK: - Guard

/// Keeps a wrong clock or an unusual backlog from emptying the Library in one run. A run is skipped when
/// - the date is more than a day earlier than the newest capture (the clock went back), or
/// - more than half of all unstarred captures would go at once (the clock jumped ahead, or Kappe was away long).
/// After a skip the cleanup waits for one more launch of Kappe at a plausible date; that launch runs it
/// (without the half check: the date was confirmed twice).
public struct CleanupGuard: Sendable {
    public enum Reason: Equatable, Sendable, CustomStringConvertible {
        case clockBeforeNewestCapture
        case tooManyAtOnce(due: Int, unstarred: Int)
        case waitingForNextLaunch

        public var description: String {
            switch self {
            case .clockBeforeNewestCapture: "the date is more than a day before the newest capture"
            case let .tooManyAtOnce(due, unstarred): "\(due) of \(unstarred) unstarred captures would go at once"
            case .waitingForNextLaunch: "waiting for the next launch at a plausible date"
            }
        }
    }

    public enum Decision: Equatable, Sendable {
        case run
        case skip(Reason)
    }

    /// Where the hold is kept between launches: the id of the launch that skipped, or nil.
    public protocol HoldStore: Sendable {
        var heldAtLaunch: String? { get nonmutating set }
    }

    /// UserDefaults "cleanup.heldAtLaunch".
    public final class DefaultsHold: HoldStore, @unchecked Sendable {
        public static let key = "cleanup.heldAtLaunch"
        private let defaults: UserDefaults
        public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
        public var heldAtLaunch: String? {
            get { defaults.string(forKey: Self.key) }
            set { defaults.set(newValue, forKey: Self.key) }
        }
    }

    /// This process: a new id on every launch of Kappe.
    public static let thisLaunch = UUID().uuidString

    public static let clockTolerance: TimeInterval = 24 * 60 * 60

    let hold: any HoldStore
    let launch: String

    public init(hold: any HoldStore = DefaultsHold(), launch: String = CleanupGuard.thisLaunch) {
        self.hold = hold
        self.launch = launch
    }

    /// Whether this run may go ahead; records or clears the hold.
    public func check(now: Date, newestCreated: Date?, due: Int, unstarred: Int) -> Decision {
        if let newestCreated, now < newestCreated.addingTimeInterval(-Self.clockTolerance) {
            hold.heldAtLaunch = launch
            return .skip(.clockBeforeNewestCapture)
        }
        if let held = hold.heldAtLaunch {
            guard held != launch else { return .skip(.waitingForNextLaunch) }
            hold.heldAtLaunch = nil
            return .run
        }
        if unstarred > 0, due * 2 > unstarred {
            hold.heldAtLaunch = launch
            return .skip(.tooManyAtOnce(due: due, unstarred: unstarred))
        }
        return .run
    }
}

// MARK: - Index

extension CaptureStore {
    /// Captures with a Text note the user edited: kept by the cleanup with their note.
    static let editedNoteSQL = """
        EXISTS (SELECT 1 FROM notes n WHERE n.capture_id = captures.id AND n.deleted_at IS NULL AND n.user_edited = 1)
        """

    /// Captures the cleanup may take that were created before `createdBefore`, oldest first: not deleted,
    /// not starred, not on the Shelf, no edited Text note, not in `excluding`.
    public func cleanupCandidates(createdBefore: Date, excluding: Set<UUID> = [], limit: Int) async throws -> [Capture] {
        try await writer.read { db in
            var sql = """
                SELECT * FROM captures WHERE deleted_at IS NULL AND starred = 0 AND on_shelf = 0 AND created_at < ?
                AND found_in_folder = 0 AND NOT \(Self.editedNoteSQL)
                """
            var arguments: [any DatabaseValueConvertible] = [createdBefore]
            if !excluding.isEmpty {
                sql += " AND id NOT IN (\(Array(repeating: "?", count: excluding.count).joined(separator: ",")))"
                arguments += excluding.map(Capture.key)
            }
            sql += " ORDER BY created_at ASC LIMIT ?"
            arguments.append(limit)
            return try Capture.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    /// For CleanupGuard: the newest capture's date, how many captures the run would take (`cleanupCandidates`
    /// without a limit) and how many unstarred captures there are.
    public func cleanupCounts(createdBefore: Date, excluding: Set<UUID> = []) async throws -> (newest: Date?, due: Int, unstarred: Int) {
        try await writer.read { db in
            let newest = try Date.fetchOne(db, sql: "SELECT MAX(created_at) FROM captures WHERE deleted_at IS NULL")
            let unstarred = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM captures WHERE deleted_at IS NULL AND starred = 0") ?? 0
            var sql = """
                SELECT COUNT(*) FROM captures WHERE deleted_at IS NULL AND starred = 0 AND on_shelf = 0 AND created_at < ?
                AND found_in_folder = 0 AND NOT \(Self.editedNoteSQL)
                """
            var arguments: [any DatabaseValueConvertible] = [createdBefore]
            if !excluding.isEmpty {
                sql += " AND id NOT IN (\(Array(repeating: "?", count: excluding.count).joined(separator: ",")))"
                arguments += excluding.map(Capture.key)
            }
            let due = try Int.fetchOne(db, sql: sql, arguments: StatementArguments(arguments)) ?? 0
            return (newest, due, unstarred)
        }
    }

    /// Images found in a capture folder rather than taken by Kappe: the cleanup never takes them.
    public func foundInFolder() async throws -> Set<UUID> {
        try await writer.read { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM captures WHERE deleted_at IS NULL AND found_in_folder = 1")
            return Set(ids.compactMap(UUID.init(uuidString:)))
        }
    }

    /// Captures whose Text note the user edited (Leaving soon leaves them out, as the cleanup does).
    public func capturesWithEditedNotes() async throws -> Set<UUID> {
        try await writer.read { db in
            let ids = try String.fetchAll(db, sql: """
                SELECT capture_id FROM notes WHERE deleted_at IS NULL AND user_edited = 1 AND capture_id IS NOT NULL
                """)
            return Set(ids.compactMap(UUID.init(uuidString:)))
        }
    }

    /// The cleanup moved the files to the Trash: the capture (and its note, when it went too) are deleted.
    public func markCleanedUp(captureID: UUID, noteID: UUID?, at date: Date) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE captures SET deleted_at = ?, on_shelf = 0 WHERE id = ?", arguments: [date, Capture.key(captureID)])
            if db.changesCount == 0 { throw StoreError.notFound(captureID) }
            if let noteID {
                try db.execute(sql: "UPDATE notes SET deleted_at = ? WHERE id = ?", arguments: [date, Capture.key(noteID)])
            }
        }
    }
}
