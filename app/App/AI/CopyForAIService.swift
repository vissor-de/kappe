// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeAI
import KappeCore
import KappeIntelligence
import OSLog

/// Copy for AI from the Shelf, the Library and the editor: prepares the images with KappeAI's `CopyForAI`
/// off the main thread, puts them on the clipboard and shows the Copy-ai.png toast with the final size.
@MainActor
enum CopyForAIService {
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "copy-for-ai")

    /// One capture's library file (the rendered result, so edits are included).
    struct Source: Sendable {
        let file: URL
        let label: String?
        let date: Date
        /// The stored Apple Intelligence description, when "Copy with description" is on.
        let description: String?

        @MainActor init(file: URL, capture: Capture) {
            self.file = file
            label = CopyForAIService.label(for: capture)
            date = capture.createdAt
            description = CopyForAIService.description(for: capture)
        }
    }

    /// The user's title, else the Apple Intelligence title, else the app, for the file name.
    nonisolated static func label(for capture: Capture) -> String? {
        if let title = capture.displayTitle { return title }
        if let app = capture.sourceAppName, !app.isEmpty { return app }
        return nil
    }

    /// The description that goes along ("Copy with description" on, Apple Intelligence available, and made
    /// from the image as it is now).
    static func description(for capture: Capture) -> String? {
        guard Settings.shared.copyWithDescription, IntelligenceService.shared.isAvailable else { return nil }
        return capture.currentAIDescription
    }

    /// Captures in the given (selection) order; more than ten shows the error toast instead.
    static func copy(_ sources: [Source], screen: NSScreen?) {
        guard !sources.isEmpty else { return }
        do {
            try CopyForAI.checkCount(sources.count)
        } catch {
            CaptureToast.shared.show(.info(CopyForAI.tooManyMessage, detail: nil), on: screen)
            return
        }
        let maxEdge = Settings.shared.copyForAIMaxSize
        Task {
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try sources.map { source in
                        var prepared = try CopyForAI.prepare(file: source.file, label: source.label, date: source.date, maxEdge: maxEdge)
                        prepared.aiDescription = source.description
                        return prepared
                    }
                }.value
                finish(prepared, screen: screen)
            } catch {
                fail(error, screen: screen)
            }
        }
    }

    /// The editor's live render. `description`: only when the render is the image it was made from.
    static func copy(image: CGImage, label: String?, date: Date, description: String? = nil, screen: NSScreen?) {
        let maxEdge = Settings.shared.copyForAIMaxSize
        Task {
            do {
                var prepared = try await Task.detached(priority: .userInitiated) {
                    try CopyForAI.prepare(image, label: label, date: date, maxEdge: maxEdge)
                }.value
                prepared.aiDescription = description
                finish([prepared], screen: screen)
            } catch {
                fail(error, screen: screen)
            }
        }
    }

    private static func finish(_ prepared: [CopyForAI.Prepared], screen: NSScreen?) {
        CopyForAI.write(prepared)
        let largest = prepared.max { $0.width * $0.height < $1.width * $1.height }!
        let size = CGSize(width: largest.width, height: largest.height)
        // Copy-ai.png shows one description; with several captures each item still carries its own.
        let description = prepared.count == 1 ? prepared[0].aiDescription : nil
        CaptureToast.shared.show(.copiedForAI(count: prepared.count, size: size, description: description), on: screen)
        let described = prepared.filter { $0.aiDescription != nil }.count
        log.notice("Copied \(prepared.count) image(s) for AI, largest \(largest.width)×\(largest.height), \(described) with description")
    }

    private static func fail(_ error: Error, screen: NSScreen?) {
        log.error("Copy for AI failed: \(error.logSummary, privacy: .public)")
        CaptureToast.shared.problem("Couldn’t copy for AI", error, on: screen)
    }

    /// At launch: temporary files older than 24 hours go, Copy for AI's and the Share sheet's.
    static func cleanUpAtLaunch() {
        Task.detached(priority: .utility) {
            let removed = CopyForAI.cleanUp()
            if removed > 0 { CopyForAIService.log.notice("Removed \(removed) old Copy for AI file(s)") }
            let shared = TemporaryFiles.removeOld(in: TemporaryFiles.shareFolder)
            if shared > 0 { CopyForAIService.log.notice("Removed \(shared) old shared file(s)") }
        }
    }
}
