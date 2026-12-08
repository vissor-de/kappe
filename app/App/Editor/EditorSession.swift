// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeEditor
import Observation
import OSLog
import UniformTypeIdentifiers

/// One open editor: the capture, its original image, the editing model and the file actions.
@MainActor
@Observable
final class EditorSession {
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "editor")

    private(set) var capture: Capture
    let fileURL: URL
    let original: CGImage
    let model: EditorModel
    /// Smart redaction: suggestions found in the original and the review's state.
    let redaction: RedactionReview
    /// Cut out mode: the subjects Vision found and the selection.
    let cutout: CutoutSession
    var zoom: CGFloat = 1
    /// The image's width on screen (canvas width × zoom), for the privacy banner above it.
    var imageDisplayWidth: CGFloat = 0
    /// The desktop picture for the Wallpaper background, loaded when first needed.
    private(set) var wallpaper: CGImage?
    @ObservationIgnored private var wallpaperLoaded = false
    @ObservationIgnored weak var canvas: EditorScrollView?
    private let storage: EditStorage
    /// The document as last saved (or loaded), to tell whether there is anything to save.
    private var savedDocument: EditDocument

    init(capture: Capture, fileURL: URL, session: EditStorage.Session, storage: EditStorage) {
        self.capture = capture
        self.fileURL = fileURL
        original = session.original
        model = EditorModel(document: session.document)
        redaction = RedactionReview(model: model)
        cutout = CutoutSession(model: model, original: session.original, captureID: capture.id)
        savedDocument = session.document
        self.storage = storage
        model.setDefaultBackground(PresentationBackground(rawValue: Settings.shared.windowBackground.rawValue) ?? .none)
    }

    /// Every way of picking a tool (rail, single-key shortcut) comes here. Cut out with nothing to lift
    /// explains why in a toast and keeps the current tool; switched off in Settings it beeps, as before.
    func select(_ tool: EditorTool) {
        guard EditorToolAvailability.isEnabled(tool) else {
            NSSound.beep()
            return
        }
        if tool == .cutout, !cutout.availability.opensTool {
            explainNothingToLift()
            return
        }
        model.tool = tool
    }

    /// The toast for an image Cut out has nothing to lift from, on the editor's screen.
    func explainNothingToLift() {
        let message = CutoutAvailability.nothingToast
        CaptureToast.shared.show(.info(message.title, detail: message.detail), on: canvas?.window?.screen)
    }

    /// Save as capture in cut out mode: a new capture titled after this one.
    func saveCutout() {
        cutout.save(as: capture, title: title, screen: canvas?.window?.screen)
    }

    /// Original and Blur keep a lifted subject in place: the first try to move it in this editor window says so.
    @ObservationIgnored private var explainedLiftStaysInPlace = false

    func explainLiftStaysInPlace() {
        guard !explainedLiftStaysInPlace else { return }
        explainedLiftStaysInPlace = true
        CaptureToast.shared.info("Switch the background to Colour to move the subject.", on: canvas?.window?.screen)
    }

    func saveSubject() {
        cutout.saveSubject(as: capture, title: title, screen: canvas?.window?.screen)
    }

    static func open(_ capture: Capture, saveFolder: URL, storage: EditStorage = .default) async -> EditorSession? {
        let file = capture.fileURL(saveFolder: saveFolder)
        let id = capture.id, scale = capture.scale
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try storage.load(id: id, file: file, scale: scale)
            }.value
            let session = EditorSession(capture: capture, fileURL: file, session: loaded, storage: storage)
            if loaded.startedFresh { await session.recordStartedFresh(screen: nil) }
            session.startRedactionScan()
            session.cutout.detect()
            return session
        } catch {
            log.error("Could not open \(capture.relativePath, privacy: .private) in the editor: \(error.logSummary, privacy: .public)")
            return nil
        }
    }

    /// Detection runs in the background on the original; the banner appears when it finds something.
    private func startRedactionScan() {
        let id = capture.id
        let source = storage.originalURL(id: id) ?? fileURL
        let edited = storage.hasEdits(id: id)
        let original = original, size = model.document.imageSize
        Task { await redaction.scan(id: id, original: original, source: source, edited: edited, imageSize: size) }
    }

    var hasChanges: Bool { model.document != savedDocument }
    /// The original can come back: the capture has saved edits, or this session has changed something.
    var canRevert: Bool { storage.hasEdits(id: capture.id) || !model.document.isUnedited }

    // MARK: Header

    /// Title, else the Apple Intelligence title, else the file name without its extension.
    var title: String {
        if let title = capture.displayTitle { return title }
        return (capture.fileName as NSString).deletingPathExtension
    }

    /// The header shows a sparkle before an Apple Intelligence title (Editor-redact-light.png).
    var showsAITitle: Bool { capture.showsAITitle }

    /// "Fennick, today 11:05, edited" (Editor-light.png).
    var subtitle: String {
        let stamp = Self.stamp(capture.createdAt)
        var parts: [String] = []
        if let app = capture.sourceAppName, !app.isEmpty { parts.append(app) }
        parts.append(stamp)
        if storage.hasEdits(id: capture.id) || hasChanges { parts.append("edited") }
        return parts.joined(separator: ", ")
    }

    static func stamp(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_GB_POSIX")
        time.dateFormat = "HH:mm"
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "today"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            day = "yesterday"
        } else {
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "dMMM" : "dMMMy")
            day = f.string(from: date)
        }
        return "\(day) \(time.string(from: date))"
    }

    var zoomText: String { "\(Int((zoom * 100).rounded()))%" }

    // MARK: Wallpaper

    /// Loads the desktop picture of the editor's screen once (as window capture does), when the
    /// Wallpaper background is in use. Without one the renderer uses Dark.
    func loadWallpaperIfNeeded() async {
        guard !wallpaperLoaded, model.document.presentation.background == .wallpaper else { return }
        wallpaperLoaded = true
        guard let screen = canvas?.window?.screen ?? NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen), !url.hasDirectoryPath else {
            Self.log.notice("Editor: no wallpaper image found, Dark is used")
            return
        }
        wallpaper = await Task.detached(priority: .userInitiated) { Self.loadImage(url, maxPixels: 4096) }.value
    }

    nonisolated private static func loadImage(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Output

    /// The finished image at full resolution.
    func rendered() -> CGImage? {
        EditRenderer.render(model.document, original: original, wallpaper: wallpaper)
    }

    /// Copy for AI of the live render (edits included, saved or not).
    func copyForAI() {
        model.finishText()
        guard let image = rendered() else { return }
        let screen = canvas?.window?.screen
        let unchanged = !hasChanges   // the render is the saved file the description was made from
        let id = capture.id, fallback = capture
        Task {
            // The row as it is now: it may have been named since the editor opened.
            let current = (try? await AppServices.captureStore?.capture(id: id)) ?? fallback
            let label = CopyForAIService.label(for: current)
            // Unsaved edits may hide what the description mentions; saved ones are checked by currentAIDescription.
            let description = unchanged ? CopyForAIService.description(for: current) : nil
            CopyForAIService.copy(image: image, label: label, date: current.createdAt, description: description, screen: screen)
        }
    }

    func copyImage() {
        model.finishText()
        guard let image = rendered(), let data = try? EditStorage.encode(image, as: .png, scale: model.document.scale) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        pasteboard.writeObjects([item])
    }

    /// Exports PNG or JPEG anywhere; the library is not touched.
    func saveAs() {
        model.finishText()
        let panel = NSSavePanel()
        panel.title = "Save As"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let format = NSPopUpButton(frame: .zero, pullsDown: false)
        format.addItems(withTitles: ["PNG", "JPEG"])
        let label = NSTextField(labelWithString: "Format:")
        let accessory = NSStackView(views: [label, format])
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = accessory
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = title + ".png"
        let formatAction = FormatTarget(panel: panel, popup: format)
        format.target = formatAction
        format.action = #selector(FormatTarget.changed)
        let window = canvas?.window
        let run: (NSApplication.ModalResponse) -> Void = { [self] response in
            _ = formatAction
            guard response == .OK, let url = panel.url else { return }
            let type: UTType = format.indexOfSelectedItem == 1 ? .jpeg : .png
            guard let image = EditRenderer.render(EditStorage.forOutput(model.document, type: type), original: original,
                                                  wallpaper: wallpaper) else { return }
            do {
                try EditStorage.encode(image, as: type, scale: model.document.scale).write(to: url, options: .atomic)
            } catch {
                Self.log.error("Save as failed: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.problem("Couldn’t save the image", error, on: window?.screen)
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: run) } else { run(panel.runModal()) }
    }

    func share(from view: NSView, at rect: NSRect) {
        model.finishText()
        guard let image = EditRenderer.render(EditStorage.forOutput(model.document, type: EditStorage.type(for: fileURL)),
                                              original: original, wallpaper: wallpaper) else { return }
        // Removed at the next launch once a day old (CopyForAIService.cleanUpAtLaunch).
        let url = TemporaryFiles.shareFolder.appendingPathComponent(capture.fileName)
        do {
            try Paths.ensureDirectory(url.deletingLastPathComponent())
            try EditStorage.encode(image, as: EditStorage.type(for: fileURL), scale: model.document.scale).write(to: url, options: .atomic)
        } catch {
            Self.log.error("Share: could not write the image: \(error.logSummary, privacy: .public)")
            CaptureToast.shared.problem("Couldn’t share the image", error, on: view.window?.screen)
            return
        }
        NSSharingServicePicker(items: [url]).show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    /// Removes every object, the crop, background and padding (undoable); saving then puts the original file back.
    /// Dismissed redaction suggestions stay dismissed.
    func revertToOriginal() {
        model.replaceDocument(EditDocument(imageWidth: model.document.imageWidth, imageHeight: model.document.imageHeight,
                                           scale: model.document.scale, dismissedRedactions: model.document.dismissedRedactions))
    }

    // MARK: Changed in another app

    static let changedElsewhereTitle = "This capture changed in another app."
    static let changedElsewhereDetail = "Kappe started fresh from the new version."

    /// A save found the library file changed in another app: nothing was written, and the editor should be
    /// opened again on the new version (`EditorWindowController.reopenFresh`).
    private(set) var startedFresh = false

    /// The library file changed in another app and is the new original: the index forgets the edit and takes
    /// the file as it is, and the user is told.
    func recordStartedFresh(screen: NSScreen?) async {
        Self.log.notice("Editor: the capture changed in another app; its old original and edits went to the Trash")
        CaptureToast.shared.info(Self.changedElsewhereTitle, detail: Self.changedElsewhereDetail, on: screen)
        let id = capture.id, file = fileURL
        guard let stats = try? await Task.detached(priority: .userInitiated, operation: { try EditStorage.stats(file) }).value else { return }
        try? await AppServices.captureStore?.recordEdit(id: id, editedAt: nil, size: stats.size, modified: stats.modified,
                                                        width: stats.pixelWidth, height: stats.pixelHeight)
        capture.editedAt = nil
        EditorServices.captureChanged(id)
    }

    // MARK: Save

    /// Writes the rendering over the library file (original and JSON kept), updates the index,
    /// thumbnails and text recognition. Nothing happens when nothing changed.
    /// False when writing failed (the user is told); the edits are still in the model.
    @discardableResult
    func save() async -> Bool {
        model.finishText()
        // A crop being chosen is kept, as shown.
        if model.isCropping { model.applyCrop() }
        let document = model.document
        guard document != savedDocument else { return true }
        await loadWallpaperIfNeeded()
        let storage = storage, id = capture.id, file = fileURL, original = original, wallpaper = wallpaper
        do {
            let saved = try await Task.detached(priority: .userInitiated) {
                try storage.save(document, id: id, file: file, original: original, wallpaper: wallpaper)
            }.value
            savedDocument = document
            model.markSaved()
            let editedAt: Date? = document.isUnedited ? nil : Date()
            try await AppServices.captureStore?.recordEdit(id: id, editedAt: editedAt, size: saved.size, modified: saved.modified,
                                                           width: saved.pixelWidth, height: saved.pixelHeight)
            capture.editedAt = editedAt
            EditorServices.captureChanged(id)
            Self.log.notice("Saved edits of \(self.capture.relativePath, privacy: .private): \(document.annotations.count) objects, crop \(document.crop != nil), padding \(document.presentation.padding)")
        } catch EditStorage.StorageError.changedElsewhere {
            // Their version stays; the edits made on the old one are not applied to it.
            savedDocument = model.document
            model.markSaved()
            startedFresh = true
            await recordStartedFresh(screen: canvas?.window?.screen)
        } catch {
            Self.log.error("Saving edits failed: \(error.logSummary, privacy: .public)")
            CaptureToast.shared.problem("Couldn’t save your edits", error, on: canvas?.window?.screen)
            return false
        }
        return true
    }
}

/// Switches the save panel's file type with the Format pop-up.
private final class FormatTarget: NSObject {
    let panel: NSSavePanel
    let popup: NSPopUpButton
    init(panel: NSSavePanel, popup: NSPopUpButton) {
        self.panel = panel
        self.popup = popup
    }

    @MainActor @objc func changed() {
        let jpeg = popup.indexOfSelectedItem == 1
        panel.allowedContentTypes = [jpeg ? .jpeg : .png]
        let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + (jpeg ? ".jpg" : ".png")
    }
}
