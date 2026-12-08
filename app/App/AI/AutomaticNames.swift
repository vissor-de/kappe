// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeIntelligence
import OSLog

/// Automatic names (Phase 10): wires KappeIntelligence's NamingQueue into the app.
///
/// - A capture is named once its text recognition is done (or right away when recognition is off),
///   while "Automatic names" is on and Apple Intelligence is available.
/// - The backfill names older captures, newest first, on power or above 30 % battery, and waits
///   while a capture overlay is open.
/// - With a name, the file is renamed to "<title> 2026-12-07 at 11.05.32.png" (the Automatic names row
///   says the title is "used in the file name"), unless the capture has the user's title, a name given
///   in Finder, or is open in the editor.
/// - A capture named within 30 s of being taken gets the Shelf-light.png toast
///   "Saved as “…” | Apple Intelligence".
@MainActor
final class AutomaticNames {
    static let shared = AutomaticNames()
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")
    /// How long after a capture its name still gets the "Saved as" toast.
    static let toastWindow: TimeInterval = 30

    private(set) var queue: NamingQueue?
    private var displays: [UUID: CGDirectDisplayID] = [:]

    func start() {
        let service = IntelligenceService.shared
        service.start()
        guard let store = AppServices.captureStore else { return }
        let settings = Settings.shared
        let queue = NamingQueue(
            store: store, model: SystemNamingModel(), folder: settings.saveFolder, requireText: settings.recognizeText,
            isEnabled: { await MainActor.run { Settings.shared.automaticNames && IntelligenceService.shared.isAvailable } },
            backfillAllowed: {
                let power = PowerState.current()
                let overlay = await MainActor.run { CaptureCoordinator.shared.isOverlayOpen }
                return BackfillPolicy.allows(power: power, overlayOpen: overlay)
            },
            named: { capture, naming, fresh in
                await AutomaticNames.shared.named(capture, naming: naming, fresh: fresh)
            })
        self.queue = queue
        service.onChange { _ in AutomaticNames.shared.kick() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { IntelligenceService.shared.refresh() }
        }
        observeSettings()
        if service.isAvailable {
            Task.detached(priority: .utility) {
                let waiting = (try? await store.countNeedingNames()) ?? 0
                AutomaticNames.log.notice("Automatic names: \(waiting) capture(s) without a name")
            }
        }
        kick()
    }

    func kick() {
        guard let queue else { return }
        Task { await queue.kick() }
    }

    /// Text recognition finished for `id` (TextRecognitionQueue).
    nonisolated func textFinished(_ id: UUID) async {
        guard let queue = await MainActor.run(body: { self.queue }) else { return }
        await queue.captureReady(id)
    }

    /// A capture was just saved. With text recognition on it is named once its text is in.
    func captureSaved(_ id: UUID, displayID: CGDirectDisplayID?) {
        if let displayID { displays[id] = displayID }
        guard !Settings.shared.recognizeText, let queue else { return }
        Task { await queue.captureReady(id) }
    }

    /// The overlay closed: a held backfill may go on.
    func overlayClosed() { kick() }

    private func named(_ capture: Capture, naming: Naming, fresh: Bool) async {
        let display = displays.removeValue(forKey: capture.id)
        if let store = AppServices.captureStore, EditorWindowController.open[capture.id] == nil {
            let folder = Settings.shared.saveFolder
            do {
                if let path = try await CaptureRenamer.rename(capture, to: naming.title, saveFolder: folder, store: store) {
                    Self.log.info("Renamed \(capture.fileName, privacy: .private) to \((path as NSString).lastPathComponent, privacy: .private)")
                }
            } catch let skip as CaptureRenamer.Skip {
                Self.log.debug("Kept the file name of \(capture.fileName, privacy: .private): \(String(describing: skip), privacy: .public)")
            } catch {
                Self.log.error("Could not rename \(capture.fileName, privacy: .private): \(error.logSummary, privacy: .public)")
            }
        }
        guard fresh, capture.showsAITitle, Date().timeIntervalSince(capture.createdAt) < Self.toastWindow else { return }
        let screen = display.flatMap { id in NSScreen.screens.first { $0.displayID == id } }
        CaptureToast.shared.show(.savedAs(title: naming.title), on: screen)
    }

    private func observeSettings() {
        withObservationTracking {
            _ = Settings.shared.automaticNames
            _ = Settings.shared.recognizeText
            _ = Settings.shared.saveFolder
        } onChange: {
            Task { @MainActor in
                let names = AutomaticNames.shared
                if let queue = names.queue {
                    let settings = Settings.shared
                    let folder = settings.saveFolder, requireText = settings.recognizeText
                    Task {
                        await queue.setFolder(folder)
                        await queue.setRequireText(requireText)
                    }
                }
                names.observeSettings()
            }
        }
    }
}
