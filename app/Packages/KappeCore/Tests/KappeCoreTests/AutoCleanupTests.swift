// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import KappeCore

/// A Trash for tests: moves files into a folder of its own (the real Trash is never touched).
/// Paths listed in `unavailable` fail as on a volume without a Trash.
final class FolderTrash: Trash, @unchecked Sendable {
    let folder: URL
    var unavailable: Set<String> = []
    private(set) var moved: [(from: URL, to: URL)] = []
    private let lock = NSLock()

    init() throws { folder = try temporaryDirectory().appendingPathComponent("Trash", isDirectory: true) }

    func trash(_ url: URL) throws {
        if unavailable.contains(url.lastPathComponent) {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: target)
        lock.withLock { moved.append((url, target)) }
    }

    func trashed(_ name: String) -> URL? { lock.withLock { moved.first { $0.from.lastPathComponent == name }?.to } }
}

private struct Fixture {
    let store: CaptureStore
    let folder: URL
    let support: URL
    let trash: FolderTrash
    let now = Date(timeIntervalSince1970: 1_796_000_000)

    init() throws {
        let db = try makeDatabase()
        store = CaptureStore(database: db)
        folder = try temporaryDirectory().appendingPathComponent("Kappe", isDirectory: true)
        support = try temporaryDirectory()
        trash = try FolderTrash()
    }

    var cleanup: AutoCleanup { AutoCleanup(store: store, editFiles: EditFiles(base: support), trash: trash) }

    /// A capture `days` old with its file on disk.
    @discardableResult
    func capture(_ name: String, days: Double, starred: Bool = false, onShelf: Bool = false) async throws -> Capture {
        var c = sampleCapture(now.addingTimeInterval(-days * 86_400), name: name + ".png")
        c.starred = starred
        c.onShelf = onShelf
        let url = c.fileURL(saveFolder: folder)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: url)
        try await store.insert(c)
        return c
    }

    /// Its Text note as Keep as text writes it (not edited).
    @discardableResult
    func note(for capture: Capture) async throws -> Note {
        let path = NoteFile.relativePath(forImage: capture.relativePath)
        let note = Note(captureID: capture.id, relativePath: path, title: "Note", createdAt: capture.createdAt)
        try Data("# Note\n\nText".utf8).write(to: folder.appendingPathComponent(path))
        try await store.insertNote(note, body: "# Note\n\nText")
        return note
    }

    func editFiles(for capture: Capture) throws {
        for (dir, ext) in [("originals", "png"), ("edits", "json")] {
            let d = support.appendingPathComponent(dir, isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: d.appendingPathComponent(Capture.key(capture.id) + "." + ext))
        }
    }

    func live() async throws -> Set<String> { Set(try await store.liveCaptures().map(\.fileName)) }
}

@Suite struct AutoCleanupTests {
    let rule = CleanupRule(enabled: true, afterDays: 30)

    @Test func takesOnlyUnstarredCapturesOlderThanTheAge() async throws {
        let f = try Fixture()
        try await f.capture("old", days: 31)
        try await f.capture("young", days: 29)
        try await f.capture("starred", days: 90, starred: true)
        try await f.capture("shelf", days: 90, onShelf: true)
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 1)
        #expect(try await f.live() == ["young.png", "starred.png", "shelf.png"])
        #expect(f.trash.trashed("old.png") != nil)
    }

    @Test func respectsTheChosenDays() async throws {
        let f = try Fixture()
        try await f.capture("a", days: 8)
        try await f.capture("b", days: 40)
        try await f.capture("c", days: 100)
        _ = try await f.cleanup.run(rule: CleanupRule(enabled: true, afterDays: 90), saveFolder: f.folder, now: f.now)
        #expect(try await f.live() == ["a.png", "b.png"])
        _ = try await f.cleanup.run(rule: CleanupRule(enabled: true, afterDays: 7), saveFolder: f.folder, now: f.now)
        #expect(try await f.live().isEmpty)
    }

    @Test func offTakesNothing() async throws {
        let f = try Fixture()
        try await f.capture("old", days: 365)
        let report = try await f.cleanup.run(rule: CleanupRule(enabled: false, afterDays: 7), saveFolder: f.folder, now: f.now)
        #expect(report == CleanupReport())
        #expect(try await f.live() == ["old.png"])
    }

    @Test func keepsCapturesOpenInTheEditorOrPinned() async throws {
        let f = try Fixture()
        let open = try await f.capture("open", days: 60)
        let pinned = try await f.capture("pinned", days: 60)
        try await f.capture("other", days: 60)
        _ = try await f.cleanup.run(rule: rule, saveFolder: f.folder, kept: [open.id, pinned.id], now: f.now)
        #expect(try await f.live() == ["open.png", "pinned.png"])
    }

    @Test func keepsCapturesWhoseNoteTheUserEdited() async throws {
        let f = try Fixture()
        let edited = try await f.capture("edited", days: 60)
        let note = try await f.note(for: edited)
        try await f.store.updateNote(id: note.id, title: "Note", body: "# Note\n\nMine", modifiedAt: f.now, size: nil, mtime: nil)
        let cleaned = try await f.capture("cleaned", days: 60)
        let aiNote = try await f.note(for: cleaned)
        // The Apple Intelligence clean-up is not the user's edit.
        try await f.store.updateNote(id: aiNote.id, title: "Note", body: "# Note\n\nText", modifiedAt: f.now, size: nil, mtime: nil,
                                     aiCleaned: true)
        #expect(try await f.store.capturesWithEditedNotes() == [edited.id])
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 1)
        #expect(report.notes == 1)
        #expect(try await f.live() == ["edited.png"])
        #expect(try await f.store.note(id: note.id)?.deletedAt == nil)
        #expect(try await f.store.note(id: aiNote.id)?.deletedAt == f.now)
    }

    @Test func notesOriginalsAndEditsGoToTheTrashToo() async throws {
        let f = try Fixture()
        let c = try await f.capture("edited image", days: 45)
        let note = try await f.note(for: c)
        try f.editFiles(for: c)
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 1 && report.notes == 1 && report.editFiles == 2)
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: c.fileURL(saveFolder: f.folder).path))
        #expect(!fm.fileExists(atPath: note.fileURL(saveFolder: f.folder).path))
        #expect(f.trash.trashed("edited image.png") != nil && f.trash.trashed("edited image.md") != nil)
        #expect(f.trash.trashed(Capture.key(c.id) + ".png") != nil && f.trash.trashed(Capture.key(c.id) + ".json") != nil)
        #expect(try await f.store.capture(id: c.id)?.deletedAt == f.now)
        #expect(try await f.store.note(id: note.id)?.deletedAt == f.now)
    }

    @Test func aVolumeWithoutTrashKeepsTheFile() async throws {
        let f = try Fixture()
        f.trash.unavailable = ["stuck.png"]
        let stuck = try await f.capture("stuck", days: 60)
        try await f.note(for: stuck)
        try await f.capture("fine", days: 60)
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 1)
        #expect(report.trashUnavailable == 1)
        #expect(try await f.live() == ["stuck.png"])
        #expect(FileManager.default.fileExists(atPath: stuck.fileURL(saveFolder: f.folder).path))
        #expect(try await f.store.note(forCapture: stuck.id) != nil)   // its note stays too
    }

    @Test func aMissingFileIsMarkedDeleted() async throws {
        let f = try Fixture()
        let c = try await f.capture("gone", days: 60)
        try FileManager.default.removeItem(at: c.fileURL(saveFolder: f.folder))
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 1)
        #expect(try await f.live().isEmpty)
    }

    @Test func worksInBatchesOf200() async throws {
        let f = try Fixture()
        for i in 0..<230 { try await f.capture("c\(i)", days: 40 + Double(i) / 100) }
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 230)
        #expect(report.batches == 2)
        #expect(try await f.live().isEmpty)
    }

    @Test func leavingSoonIsWhatTheCleanupTakesWithinSevenDays() async throws {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        func capture(_ days: Double, starred: Bool = false, onShelf: Bool = false) -> Capture {
            var c = sampleCapture(now.addingTimeInterval(-days * 86_400))
            c.starred = starred
            c.onShelf = onShelf
            return c
        }
        let kept = capture(40)
        #expect(rule.leavesSoon(capture(24), kept: [], now: now))
        #expect(!rule.leavesSoon(capture(22), kept: [], now: now))
        #expect(rule.leavesSoon(capture(40), kept: [], now: now))
        #expect(!rule.leavesSoon(capture(40, starred: true), kept: [], now: now))
        #expect(!rule.leavesSoon(capture(40, onShelf: true), kept: [], now: now))
        #expect(!rule.leavesSoon(kept, kept: [kept.id], now: now))
        #expect(!CleanupRule(enabled: false, afterDays: 30).leavesSoon(capture(40), kept: [], now: now))
        // What leaves soon is due within 7 days: 7 days later it is due.
        let soon = capture(24)
        #expect(!rule.isDue(soon, kept: [], now: now))
        #expect(rule.isDue(soon, kept: [], now: now.addingTimeInterval(7 * 86_400)))
        #expect(CleanupRule(enabled: true, afterDays: 7).leavesSoon(capture(0.1), kept: [], now: now))
    }
}

@Suite struct CleanupDefaultsTests {
    @MainActor @Test func newInstallsCleanUpAfter30Days() throws {
        let defaults = try #require(UserDefaults(suiteName: "KappeCleanupDefaults-\(UUID().uuidString)"))
        #expect(Settings(defaults: defaults).cleanupRule == CleanupRule(enabled: true, afterDays: 30))
        #expect(Settings.cleanupDayOptions == [7, 30, 90])
        defaults.set(14, forKey: Settings.Key.cleanupAfterDays)   // not an option: back to 30
        #expect(Settings(defaults: defaults).cleanupAfterDays == 30)
    }

    @Test func hiddenMenuBarItemShowsSettingsWhenKappeIsOpenedAgain() {
        #expect(MenuBarPresence.onReopen(showInMenuBar: false, onboardingCompleted: true) == .showSettings)
        #expect(MenuBarPresence.onReopen(showInMenuBar: true, onboardingCompleted: true) == .none)
        #expect(MenuBarPresence.onReopen(showInMenuBar: false, onboardingCompleted: false) == .none)   // onboarding shows instead
        #expect(MenuBarPresence.onLaunch(showInMenuBar: false, onboardingCompleted: true, launchedAsLoginItem: false) == .showSettings)
        #expect(MenuBarPresence.onLaunch(showInMenuBar: false, onboardingCompleted: true, launchedAsLoginItem: true) == .none)
        #expect(MenuBarPresence.onLaunch(showInMenuBar: true, onboardingCompleted: true, launchedAsLoginItem: false) == .none)
    }
}

@Suite struct CleanupSafetyTests {
    let rule = CleanupRule(enabled: true, afterDays: 30)

    /// The save folder set to a folder that already held the user's own images (~/Desktop, ~/Pictures):
    /// what the folder sync found there is never cleaned up, however old.
    @Test func imagesFoundInTheFolderAreNeverTaken() async throws {
        let f = try Fixture()
        try await f.capture("taken by kappe", days: 60)
        var found = sampleCapture(f.now.addingTimeInterval(-400 * 86_400), name: "holiday.png")
        let url = found.fileURL(saveFolder: f.folder)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: url)
        found.sourceAppName = nil
        var changes = FileSyncChanges()
        changes.imports = [.init(capture: found, size: 3, modified: 0)]
        try await f.store.apply(changes)
        #expect(try await f.store.foundInFolder() == [found.id])

        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 1)
        #expect(try await f.live() == ["holiday.png"])
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// A capture Kappe saves at a path the sync imported a moment earlier is Kappe's own again.
    @Test func kappesOwnSaveReplacesAFoundRow() async throws {
        let f = try Fixture()
        let c = sampleCapture(f.now.addingTimeInterval(-60 * 86_400), name: "race.png")
        var changes = FileSyncChanges()
        changes.imports = [.init(capture: c, size: 3, modified: 0)]
        try await f.store.apply(changes)
        var own = c
        own.id = UUID()
        try await f.store.insert(own)
        #expect(try await f.store.foundInFolder().isEmpty)
    }

    /// The folder is on a drive that is not connected: nothing is touched, not even the editor files.
    @Test func anUnreachableFolderIsLeftAlone() async throws {
        let f = try Fixture()
        let c = try await f.capture("on the drive", days: 60)
        try f.editFiles(for: c)
        try FileManager.default.removeItem(at: f.folder)   // as if unplugged
        let report = try await f.cleanup.run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(report.captures == 0 && report.unreachable == 1 && report.editFiles == 0)
        #expect(try await f.live() == ["on the drive.png"])
        #expect(f.trash.moved.isEmpty)
    }
}

/// The hold in memory, for the guard's tests.
private final class MemoryHold: CleanupGuard.HoldStore, @unchecked Sendable {
    var heldAtLaunch: String?
}

@Suite struct CleanupGuardTests {
    let newest = Date(timeIntervalSince1970: 1_796_000_000)

    @Test func clockBeforeTheNewestCaptureSkipsAndHolds() {
        let hold = MemoryHold()
        let first = CleanupGuard(hold: hold, launch: "A")
        // 25 hours before the newest capture: skipped.
        #expect(first.check(now: newest.addingTimeInterval(-25 * 3600), newestCreated: newest, due: 1, unstarred: 100)
                == .skip(.clockBeforeNewestCapture))
        #expect(hold.heldAtLaunch == "A")
        // Within a day (time zones, a capture from a little in the future): fine, but this launch waits.
        #expect(first.check(now: newest.addingTimeInterval(-23 * 3600), newestCreated: newest, due: 1, unstarred: 100)
                == .skip(.waitingForNextLaunch))
        // The next launch at a plausible date runs and clears the hold.
        let second = CleanupGuard(hold: hold, launch: "B")
        #expect(second.check(now: newest, newestCreated: newest, due: 1, unstarred: 100) == .run)
        #expect(hold.heldAtLaunch == nil)
    }

    @Test func nextLaunchWithTheClockStillWrongKeepsWaiting() {
        let hold = MemoryHold()
        _ = CleanupGuard(hold: hold, launch: "A").check(now: newest.addingTimeInterval(-3 * 86_400), newestCreated: newest, due: 1, unstarred: 10)
        #expect(CleanupGuard(hold: hold, launch: "B").check(now: newest.addingTimeInterval(-3 * 86_400), newestCreated: newest,
                                                           due: 1, unstarred: 10) == .skip(.clockBeforeNewestCapture))
        #expect(hold.heldAtLaunch == "B")
    }

    @Test func moreThanHalfAtOnceSkipsUntilTheNextLaunch() {
        let hold = MemoryHold()
        let first = CleanupGuard(hold: hold, launch: "A")
        #expect(first.check(now: newest, newestCreated: newest, due: 50, unstarred: 100) == .run)   // half: fine
        #expect(first.check(now: newest, newestCreated: newest, due: 51, unstarred: 100) == .skip(.tooManyAtOnce(due: 51, unstarred: 100)))
        #expect(first.check(now: newest, newestCreated: newest, due: 51, unstarred: 100) == .skip(.waitingForNextLaunch))
        // Confirmed by another launch at a plausible date: it runs, even with more than half due.
        #expect(CleanupGuard(hold: hold, launch: "B").check(now: newest, newestCreated: newest, due: 80, unstarred: 100) == .run)
        #expect(hold.heldAtLaunch == nil)
    }

    @Test func emptyLibraryRuns() {
        #expect(CleanupGuard(hold: MemoryHold(), launch: "A").check(now: newest, newestCreated: nil, due: 0, unstarred: 0) == .run)
    }

    @Test func defaultsHoldPersists() throws {
        let suite = "kappe-cleanup-guard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        CleanupGuard.DefaultsHold(defaults: defaults).heldAtLaunch = "A"
        #expect(CleanupGuard.DefaultsHold(defaults: defaults).heldAtLaunch == "A")
        #expect(defaults.string(forKey: CleanupGuard.DefaultsHold.key) == "A")
    }

    /// End to end: a clock set back a week takes nothing; a backlog of more than half waits for the next launch.
    @Test func runsAreSkippedAndThenAllowed() async throws {
        let f = try Fixture()
        try await f.capture("old-1", days: 40)
        try await f.capture("old-2", days: 40)
        try await f.capture("new", days: 1)
        try await f.capture("kept", days: 40, starred: true)
        let hold = MemoryHold()
        let rule = CleanupRule(enabled: true, afterDays: 30)
        func cleanup(_ launch: String) -> AutoCleanup {
            AutoCleanup(store: f.store, editFiles: EditFiles(base: f.support), trash: f.trash, safety: CleanupGuard(hold: hold, launch: launch))
        }

        let backInTime = try await cleanup("A").run(rule: rule, saveFolder: f.folder, now: f.now.addingTimeInterval(-8 * 86_400))
        #expect(backInTime.skipped == .clockBeforeNewestCapture && backInTime.captures == 0)

        // Two of three unstarred captures are due: more than half; the same launch keeps waiting.
        let tooMany = try await cleanup("B").run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(tooMany.skipped == nil && tooMany.captures == 2)   // B is the launch after A's hold: allowed
        #expect(try await f.live() == ["new.png", "kept.png"])
    }

    @Test func backlogWaitsForTheNextLaunch() async throws {
        let f = try Fixture()
        try await f.capture("old-1", days: 40)
        try await f.capture("old-2", days: 40)
        try await f.capture("new", days: 1)
        let hold = MemoryHold()
        let rule = CleanupRule(enabled: true, afterDays: 30)
        func cleanup(_ launch: String) -> AutoCleanup {
            AutoCleanup(store: f.store, editFiles: EditFiles(base: f.support), trash: f.trash, safety: CleanupGuard(hold: hold, launch: launch))
        }
        let first = try await cleanup("A").run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(first.skipped == .tooManyAtOnce(due: 2, unstarred: 3) && first.captures == 0)
        let sameLaunch = try await cleanup("A").run(rule: rule, saveFolder: f.folder, now: f.now.addingTimeInterval(86_400))
        #expect(sameLaunch.skipped == .waitingForNextLaunch)
        #expect(try await f.live().count == 3)
        let next = try await cleanup("B").run(rule: rule, saveFolder: f.folder, now: f.now)
        #expect(next.skipped == nil && next.captures == 2)
    }
}
