// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
import OSLog

/// Works through captures with text_status = pending, newest first, one image at a time, at utility
/// priority. Started at launch and nudged after each capture and folder import. Does nothing while
/// "Recognise text in captures" is off; text already recognised stays searchable.
public actor TextRecognitionQueue {
    private let store: CaptureStore
    private var folder: URL
    private var enabled: Bool
    private var worker: Task<Void, Never>?
    private let recognize: @Sendable (URL) throws -> String
    private let log = Logger(subsystem: "pro.kappe.Kappe", category: "vision")
    /// Called after each capture's recognition finished (text stored, or failed): Apple Intelligence names it next.
    private var onFinished: (@Sendable (UUID) async -> Void)?

    /// `recognize` is replaceable for tests.
    public init(store: CaptureStore, folder: URL, enabled: Bool,
                recognize: @escaping @Sendable (URL) throws -> String = { try TextRecognizer.recognize(fileAt: $0) }) {
        self.store = store
        self.folder = folder
        self.enabled = enabled
        self.recognize = recognize
    }

    public func setOnFinished(_ handler: (@Sendable (UUID) async -> Void)?) {
        onFinished = handler
    }

    public func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if enabled { kick() }
    }

    public func setFolder(_ folder: URL) {
        self.folder = folder
        kick()
    }

    /// Launch: failed once gets one more try, then the queue starts.
    public func start() async {
        do {
            let retried = try await store.retryFailedText()
            if retried > 0 { log.info("Retrying text recognition for \(retried) capture(s)") }
        } catch {
            log.error("Could not reset failed recognitions: \(error.logSummary, privacy: .public)")
        }
        kick()
    }

    /// Starts working if idle. Safe to call often.
    public func kick() {
        guard enabled, worker == nil else { return }
        worker = Task.detached(priority: .utility) { [weak self] in
            await self?.drain()
        }
    }

    /// Waits until the queue is idle (tests).
    public func idle() async {
        await worker?.value
    }

    private func drain() async {
        var processed = 0
        var seconds = 0.0
        var storeFailed = false
        while enabled, !Task.isCancelled {
            guard let capture = try? await store.nextPendingText() else { break }
            let url = capture.fileURL(saveFolder: folder)
            let started = Date()
            let recognize = recognize
            let result = await Task.detached(priority: .utility) { Result { try recognize(url) } }.value
            let elapsed = Date().timeIntervalSince(started)
            do {
                switch result {
                case let .success(text):
                    try await store.setRecognizedText(id: capture.id, text)
                    processed += 1
                    seconds += elapsed
                    log.info("Recognised \(capture.width)×\(capture.height) in \(Int(elapsed * 1000)) ms, \(text.count) characters")
                    await onFinished?(capture.id)
                case let .failure(error):
                    try await store.markTextFailed(id: capture.id)
                    log.error("Text recognition failed for \(capture.fileName, privacy: .private): \(error.logSummary, privacy: .public)")
                    await onFinished?(capture.id)
                }
            } catch {
                log.error("Could not store recognised text: \(error.logSummary, privacy: .public)")
                storeFailed = true
                break
            }
        }
        if processed > 0 {
            log.info("Text recognition: \(processed) capture(s) in \(String(format: "%.2f", seconds), privacy: .public) s, \(String(format: "%.2f", Double(processed) / max(seconds, 0.001)), privacy: .public) per second")
        }
        worker = nil
        // A capture may have arrived after the last check: pick it up.
        if enabled, !storeFailed, (try? await store.nextPendingText()) != nil, !Task.isCancelled { kick() }
    }
}
