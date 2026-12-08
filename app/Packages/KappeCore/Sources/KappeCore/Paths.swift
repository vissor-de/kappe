// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Well-known locations Kappe reads and writes.
public enum Paths {
    #if DEBUG
    /// The performance benchmark (launch argument `-KappeBenchmarkRoot <folder>`, Debug builds only):
    /// the library, Application Support, caches and settings all live inside that folder, so a run never
    /// touches the user's own captures. A Release build reads no such argument.
    public static let benchmarkRoot: URL? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-KappeBenchmarkRoot"), i + 1 < args.count, !args[i + 1].isEmpty else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }()
    #endif

    /// Default library folder for captures: ~/Pictures/Kappe
    public static var defaultSaveFolder: URL {
        #if DEBUG
        if let benchmarkRoot { return benchmarkRoot.appendingPathComponent("Library", isDirectory: true) }
        #endif
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
        return pictures.appendingPathComponent("Kappe", isDirectory: true)
    }

    /// ~/Library/Application Support/Kappe (index, originals, edits).
    public static var applicationSupport: URL {
        #if DEBUG
        if let benchmarkRoot { return benchmarkRoot.appendingPathComponent("Support", isDirectory: true) }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Kappe", isDirectory: true)
    }

    /// ~/Library/Caches/pro.kappe.Kappe (thumbnails, OCR results, Copy for AI files).
    public static var caches: URL {
        #if DEBUG
        if let benchmarkRoot { return benchmarkRoot.appendingPathComponent("Caches", isDirectory: true) }
        #endif
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        return base.appendingPathComponent("pro.kappe.Kappe", isDirectory: true)
    }

    /// ~/Library/Application Support/Kappe/index.sqlite
    public static var indexDatabase: URL {
        applicationSupport.appendingPathComponent("index.sqlite")
    }

    /// Creates the directory (and any missing parents) if it does not exist yet.
    public static func ensureDirectory(_ url: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            if isDir.boolValue { return }
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
