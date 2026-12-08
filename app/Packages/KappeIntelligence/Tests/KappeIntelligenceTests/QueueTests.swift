// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
@testable import KappeIntelligence
import Testing

/// Records every request; never calls a real model.
private final class MockModel: NamingModel, @unchecked Sendable {
    let readsImages: Bool
    let version = "mock-1"
    private let lock = NSLock()
    private var _inputs: [NamingInput] = []
    var delay: Duration = .zero
    var output: (NamingInput) -> RawNaming = { _ in RawNaming(title: "Settings window with two toggles", description: "A settings window.") }

    init(readsImages: Bool = false) { self.readsImages = readsImages }

    var inputs: [NamingInput] { lock.withLock { _inputs } }

    func name(_ input: NamingInput) async throws -> RawNaming {
        lock.withLock { _inputs.append(input) }
        if delay > .zero { try await Task.sleep(for: delay) }
        return output(input)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ v: Bool) { lock.withLock { value = v } }
}

private struct Setup {
    let db: IndexDatabase
    let store: CaptureStore
    let folder: URL
    let captures: [Capture]
}

/// Three captures with files and recognised text: old, mid, new.
private func setup() async throws -> Setup {
    let folder = tempDirectory()
    let db = try IndexDatabase(url: folder.appendingPathComponent("index.sqlite"))
    let store = CaptureStore(database: db)
    var captures: [Capture] = []
    for (i, seconds) in [1_000.0, 2_000, 3_000].enumerated() {
        let date = Date(timeIntervalSince1970: 1_796_641_532 + seconds)
        let name = "Kappe \(CaptureFileName.dateStamp(date)).png"
        let c = Capture(fileName: name, relativePath: "2026/12/\(name)", createdAt: date, width: 100, height: 50, scale: 2,
                        sourceAppName: "App \(i)")
        _ = try writeImage(width: 100, height: 50, to: folder.appendingPathComponent(c.relativePath))
        try await store.insert(c)
        try await store.setRecognizedText(id: c.id, "Text of capture \(i)")
        captures.append(c)
    }
    return Setup(db: db, store: store, folder: folder, captures: captures)
}

@Suite struct NamingQueueTests {
    @Test func backfillIsNewestFirstAndStoresResults() async throws {
        let s = try await setup()
        let model = MockModel()
        let queue = NamingQueue(store: s.store, model: model, folder: s.folder, requireText: true,
                                isEnabled: { true }, backfillAllowed: { true })
        await queue.kick()
        await queue.idle()
        #expect(model.inputs.map(\.appName) == ["App 2", "App 1", "App 0"])
        #expect(model.inputs[0].text == "Text of capture 2")
        #expect(model.inputs.allSatisfy { $0.image == nil })   // the model does not read images
        let row = try #require(try await s.store.capture(id: s.captures[0].id))
        #expect(row.aiTitle == "Settings window with two toggles" && row.aiDescription == "A settings window." && row.aiModelVersion == "mock-1")
        #expect(try await s.store.countNeedingNames() == 0)
    }

    @Test func imageGoesAlongWhenTheModelReadsImages() async throws {
        let s = try await setup()
        let model = MockModel(readsImages: true)
        let queue = NamingQueue(store: s.store, model: model, folder: s.folder, requireText: true,
                                isEnabled: { true }, backfillAllowed: { false })
        await queue.captureReady(s.captures[1].id)
        await queue.idle()
        #expect(model.inputs.count == 1)
        #expect(model.inputs[0].image?.width == 100)   // already under 768
    }

    @Test func powerRuleHoldsBackfillButNotNewCaptures() async throws {
        let s = try await setup()
        let model = MockModel()
        let allowed = Flag(false)
        let queue = NamingQueue(store: s.store, model: model, folder: s.folder, requireText: true, retryDelay: .seconds(3600),
                                isEnabled: { true }, backfillAllowed: { allowed.get() })
        await queue.captureReady(s.captures[0].id)
        await queue.idle()
        #expect(model.inputs.map(\.appName) == ["App 0"])
        allowed.set(true)
        await queue.kick()
        await queue.idle()
        #expect(model.inputs.map(\.appName) == ["App 0", "App 2", "App 1"])
    }

    @Test func nothingRunsWhenDisabled() async throws {
        let s = try await setup()
        let model = MockModel()
        let queue = NamingQueue(store: s.store, model: model, folder: s.folder, requireText: true,
                                isEnabled: { false }, backfillAllowed: { true })
        await queue.captureReady(s.captures[0].id)
        await queue.kick()
        await queue.idle()
        #expect(model.inputs.isEmpty)
    }

    @Test func textReadyRuleWaitsForRecognition() async throws {
        let s = try await setup()
        let date = Date(timeIntervalSince1970: 1_796_700_000)
        let pending = Capture(fileName: "p.png", relativePath: "p.png", createdAt: date, width: 1, height: 1, scale: 1, sourceAppName: "Pending")
        try await s.store.insert(pending)
        let model = MockModel()
        let queue = NamingQueue(store: s.store, model: model, folder: s.folder, requireText: true,
                                isEnabled: { true }, backfillAllowed: { true })
        await queue.kick()
        await queue.idle()
        #expect(!model.inputs.map(\.appName).contains("Pending"))
    }

    @Test func timeoutAndBadOutputLeaveTheFallback() async throws {
        let s = try await setup()
        let model = MockModel()
        model.delay = .seconds(5)
        let queue = NamingQueue(store: s.store, model: model, folder: s.folder, requireText: true, timeout: .milliseconds(50),
                                retryDelay: .seconds(3600), isEnabled: { true }, backfillAllowed: { false })
        await queue.captureReady(s.captures[2].id)
        await queue.idle()
        #expect(await queue.failures == [s.captures[2].id])
        #expect(try await s.store.capture(id: s.captures[2].id)?.aiTitle == nil)

        let bad = MockModel()
        bad.output = { _ in RawNaming(title: "Hi", description: "x") }
        let queue2 = NamingQueue(store: s.store, model: bad, folder: s.folder, requireText: true,
                                 isEnabled: { true }, backfillAllowed: { false })
        await queue2.captureReady(s.captures[1].id)
        await queue2.idle()
        #expect(try await s.store.capture(id: s.captures[1].id)?.aiTitle == nil)
    }

    @Test func userTitleIsNeverOverwritten() async throws {
        let s = try await setup()
        try await s.db.writer.write { db in
            try db.execute(sql: "UPDATE captures SET title = 'Mine' WHERE id = ?", arguments: [Capture.key(s.captures[2].id)])
        }
        let queue = NamingQueue(store: s.store, model: MockModel(), folder: s.folder, requireText: true,
                                isEnabled: { true }, backfillAllowed: { false })
        await queue.captureReady(s.captures[2].id)
        await queue.idle()
        let row = try #require(try await s.store.capture(id: s.captures[2].id))
        #expect(row.title == "Mine" && row.displayTitle == "Mine")
        #expect(row.aiTitle == "Settings window with two toggles")
        // …and its file keeps its name.
        await #expect(throws: CaptureRenamer.Skip.userTitle) {
            try await CaptureRenamer.rename(row, to: row.aiTitle!, saveFolder: s.folder, store: s.store)
        }
    }
}

@Suite struct RenameTests {
    @Test func renamesWithCollisionsAndKeepsSyncInStep() async throws {
        let s = try await setup()
        let first = try #require(try await s.store.capture(id: s.captures[0].id))
        let path = try #require(try await CaptureRenamer.rename(first, to: "Login form: sign in", saveFolder: s.folder, store: s.store))
        #expect(path == "2026/12/Login form- sign in \(CaptureFileName.dateStamp(first.createdAt)).png")
        #expect(FileManager.default.fileExists(atPath: s.folder.appendingPathComponent(path).path))
        #expect(!FileManager.default.fileExists(atPath: first.fileURL(saveFolder: s.folder).path))
        let row = try #require(try await s.store.capture(id: first.id))
        #expect(row.relativePath == path)
        let indexed = try #require(try await s.store.indexedFiles().first { $0.id == first.id })
        let attributes = try FileManager.default.attributesOfItem(atPath: s.folder.appendingPathComponent(path).path)
        #expect(indexed.size == (attributes[.size] as? NSNumber)?.int64Value)

        // Renaming again to the same title changes nothing.
        #expect(try await CaptureRenamer.rename(row, to: "Login form: sign in", saveFolder: s.folder, store: s.store) == nil)

        // A file already holding the name: " 2".
        let second = try #require(try await s.store.capture(id: s.captures[1].id))
        let taken = "Same title here \(CaptureFileName.dateStamp(second.createdAt)).png"
        try Data("x".utf8).write(to: s.folder.appendingPathComponent("2026/12/\(taken)"))
        let path2 = try await CaptureRenamer.rename(second, to: "Same title here", saveFolder: s.folder, store: s.store)
        #expect(path2 == "2026/12/Same title here \(CaptureFileName.dateStamp(second.createdAt)) 2.png")
    }

    @Test func customNamesStay() async throws {
        let s = try await setup()
        var c = try #require(try await s.store.capture(id: s.captures[0].id))
        c.fileName = "Holiday plan.png"
        await #expect(throws: CaptureRenamer.Skip.customName) {
            try await CaptureRenamer.rename(c, to: "Some new title", saveFolder: s.folder, store: s.store)
        }
    }
}
