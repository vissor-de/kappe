// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import OSLog

/// "Import a folder" (Library-empty-light.png): copies the images of a chosen folder (PNG, JPEG, HEIC, its
/// subfolders included) into the save folder under "Imported/<folder name>". The folder sync then adds
/// them to the Library like any file put there. The chosen folder is never changed. Imported images are
/// dated by the import (their creation date is set to now), so the auto cleanup counts their age from then.
@MainActor
enum LibraryImport {
    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "import")

    static func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Import a Folder"
        panel.prompt = "Import"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        WindowPresenter.activateForModal()
        guard panel.runModal() == .OK, let source = panel.url else { return }
        let target = Settings.shared.saveFolder.appendingPathComponent("Imported", isDirectory: true)
        let screen = LibraryWindowController.shared.isVisible ? NSApp.keyWindow?.screen : nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { copy(from: source, into: target) }.value
            switch result {
            case let .unreadable(error):
                log.error("Import: cannot read \(source.path, privacy: .private): \(error.logSummary, privacy: .public)")
                CaptureToast.shared.problem("Couldn’t read that folder", error, on: screen)
            case .noImages:
                log.notice("Import: no images in \(source.path, privacy: .private)")
                CaptureToast.shared.info("No images in that folder", detail: "Kappe imports PNG, JPEG and HEIC files.", on: screen)
            case let .copied(count, failed, error):
                log.notice("Import: \(count) images copied from \(source.path, privacy: .private), \(failed) failed")
                if failed > 0 {
                    CaptureToast.shared.problem(count == 0 ? "Couldn’t import the images" : "Imported \(count), \(failed) failed", error, on: screen)
                } else {
                    CaptureToast.shared.show(.copied(title: "Imported", value: count == 1 ? "1 image" : "\(count) images"), on: screen)
                }
            }
        }
    }

    enum Result: Sendable {
        case unreadable(any Error)
        case noImages
        case copied(Int, failed: Int, firstError: (any Error)?)
    }

    nonisolated static func copy(from source: URL, into importRoot: URL) -> Result {
        let fm = FileManager.default
        let files: [URL]
        do {
            guard let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey],
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                throw CocoaError(.fileReadNoPermission)
            }
            _ = try fm.contentsOfDirectory(atPath: source.path)   // throws when the folder cannot be read
            files = enumerator.compactMap { $0 as? URL }.filter { FolderScanner.isImage($0.path) }
        } catch {
            return .unreadable(error)
        }
        guard !files.isEmpty else { return .noImages }
        let target = importRoot.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        var copied = 0, failed = 0
        var firstError: (any Error)?
        let base = source.standardizedFileURL.path
        for file in files {
            var relative = String(file.standardizedFileURL.path.dropFirst(base.count))
            while relative.hasPrefix("/") { relative.removeFirst() }
            var destination = target.appendingPathComponent(relative)
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                var n = 2
                let stem = destination.deletingPathExtension().lastPathComponent, ext = destination.pathExtension
                while fm.fileExists(atPath: destination.path) {   // importing the same folder twice keeps both
                    destination = destination.deletingLastPathComponent().appendingPathComponent("\(stem) \(n).\(ext)")
                    n += 1
                }
                try fm.copyItem(at: file, to: destination)
                // The Library dates a capture by its file's creation date: an import counts from today,
                // so the cleanup does not take old images the moment they arrive.
                try? fm.setAttributes([.creationDate: Date()], ofItemAtPath: destination.path)
                copied += 1
            } catch {
                failed += 1
                if firstError == nil { firstError = error }
                if PlainError.kind(of: error) == .diskFull { failed += files.count - copied - failed; break }
            }
        }
        return .copied(copied, failed: failed, firstError: firstError)
    }
}
