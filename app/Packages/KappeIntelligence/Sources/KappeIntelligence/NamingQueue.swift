// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import OSLog

/// Names captures one at a time at utility priority, 20 s at most each.
///
/// - Captures just taken (`captureReady`, called once their text recognition is done) go first,
///   newest first, whenever naming is enabled.
/// - Then the backfill: captures without an AI title, newest first, only while `backfillAllowed`
///   (on power or above 30 % battery, no capture overlay open); checked again every minute while held.
/// - A failure (error, timeout, unusable output) is logged and the capture keeps its fallback title;
///   it is not tried again until the next launch.
public actor NamingQueue {
    public typealias Named = @Sendable (_ capture: Capture, _ naming: Naming, _ fresh: Bool) async -> Void

    private let store: CaptureStore
    private let model: any NamingModel
    private let timeout: Duration
    private let retryDelay: Duration
    private var folder: URL
    /// Text recognition is on: the backfill waits for a capture's text.
    private var requireText: Bool
    private let isEnabled: @Sendable () async -> Bool
    private let backfillAllowed: @Sendable () async -> Bool
    private let named: Named
    private let log = Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")

    private var fresh: [UUID] = []
    private var failed: Set<UUID> = []
    private var worker: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var count = 0
    private var seconds = 0.0

    public init(store: CaptureStore, model: any NamingModel, folder: URL, requireText: Bool,
                timeout: Duration = .seconds(20), retryDelay: Duration = .seconds(60),
                isEnabled: @escaping @Sendable () async -> Bool,
                backfillAllowed: @escaping @Sendable () async -> Bool,
                named: @escaping Named = { _, _, _ in }) {
        self.store = store
        self.model = model
        self.folder = folder
        self.requireText = requireText
        self.timeout = timeout
        self.retryDelay = retryDelay
        self.isEnabled = isEnabled
        self.backfillAllowed = backfillAllowed
        self.named = named
    }

    public func setFolder(_ folder: URL) { self.folder = folder }

    public func setRequireText(_ value: Bool) {
        requireText = value
        kick()
    }

    /// A capture's text recognition finished (or recognition is off): name it next.
    public func captureReady(_ id: UUID) {
        fresh.removeAll { $0 == id }
        fresh.append(id)
        kick()
    }

    /// Starts working if idle. Safe to call often.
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
        while let worker {
            await worker.value
        }
    }

    /// Captures that failed this run (tests, logs).
    public var failures: Set<UUID> { failed }

    private func drain() async {
        while !Task.isCancelled {
            guard await isEnabled() else { break }
            if let id = fresh.popLast() {
                guard !failed.contains(id), (try? await store.needsNaming(id: id)) == true,
                      let capture = try? await store.capture(id: id) else { continue }
                await process(capture, fresh: true)
                continue
            }
            guard await backfillAllowed() else {
                scheduleRetry()
                break
            }
            guard let capture = try? await store.nextNeedingName(excluding: failed, textReady: requireText) else { break }
            await process(capture, fresh: false)
        }
        if count > 0 {
            log.info("Automatic names: \(self.count) capture(s), \(String(format: "%.2f", self.seconds / Double(self.count)), privacy: .public) s each on average")
            count = 0
            seconds = 0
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

    private func process(_ capture: Capture, fresh: Bool) async {
        let started = ContinuousClock.now
        let text = (try? await store.text(for: capture.id)) ?? ""
        let url = capture.fileURL(saveFolder: folder)
        let model = model
        let image = model.readsImages ? NamingPrompt.image(at: url) : nil
        let input = NamingInput(text: text, appName: capture.sourceAppName, capturedAt: capture.createdAt, image: image)
        do {
            let raw = try await Self.withTimeout(timeout) { try await model.name(input) }
            let naming = try NamingValidator.validate(raw)
            try await store.setNaming(id: capture.id, title: naming.title, description: naming.description, modelVersion: model.version)
            let elapsed = Self.seconds(ContinuousClock.now - started)
            count += 1
            seconds += elapsed
            log.info("Named \(capture.fileName, privacy: .private) in \(Int(elapsed * 1000)) ms (\(image == nil ? "text" : "image and text", privacy: .public), \(fresh ? "new" : "backfill", privacy: .public))")
            var updated = capture
            updated.aiTitle = naming.title
            updated.aiDescription = naming.description
            updated.aiModelVersion = model.version
            await named(updated, naming, fresh)
        } catch {
            failed.insert(capture.id)
            let elapsed = Self.seconds(ContinuousClock.now - started)
            log.error("Naming \(capture.fileName, privacy: .private) failed after \(Int(elapsed * 1000)) ms: \(error.logSummary, privacy: .public)")
        }
    }

    public enum Failure: Error, Equatable {
        case timedOut
    }

    /// `operation`, or `Failure.timedOut` once `limit` has passed (the operation is cancelled).
    static func withTimeout<T: Sendable>(_ limit: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw Failure.timedOut }
            return result
        }
    }

    static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
