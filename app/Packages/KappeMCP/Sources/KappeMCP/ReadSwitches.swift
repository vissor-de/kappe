// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// The "What Claude can read" switches of the Claude settings tab (Settings-claude-light.png), read from the
/// app's defaults domain on every tool call, read-only. Each switch gates its own data:
/// - Recent captures: list_recent, get_latest, and get_screenshot of any capture;
/// - Search by text in captures: search (recognised text, title, note, app, file name) and
///   get_screenshot of any capture (search results are meant to be opened);
/// - Starred captures: list_starred, and get_screenshot of starred captures.
/// - Text notes (list_notes, get_note, note matches in search) go with Search by text in captures: the
///   settings have no switch of their own for them.
public struct ReadSwitches: Equatable, Sendable {
    public var recent: Bool
    public var textSearch: Bool
    public var starred: Bool

    public init(recent: Bool = true, textSearch: Bool = true, starred: Bool = true) {
        self.recent = recent
        self.textSearch = textSearch
        self.starred = starred
    }

    /// The app's defaults domain.
    public static let appDomain = "pro.kappe.Kappe"

    /// Every switch defaults to on, as in the app.
    public static func load(suite: String = appDomain) -> ReadSwitches {
        let defaults = Preferences(domain: suite)
        func bool(_ key: String) -> Bool { defaults.value(key) as? Bool ?? true }
        return ReadSwitches(recent: bool(Settings.Key.claudeReadsRecent),
                            textSearch: bool(Settings.Key.claudeReadsTextSearch),
                            starred: bool(Settings.Key.claudeReadsStarred))
    }

    /// The library folder the app saves to (captures without their own root live there).
    public static func saveFolder(suite: String = appDomain) -> URL {
        let defaults = Preferences(domain: suite)
        if let path = (defaults.value(Settings.Key.saveFolderPath) ?? defaults.value("saveFolderPath")) as? String,
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return Paths.defaultSaveFolder
    }

    public static let recentOff = "Recent captures are turned off in Kappe settings."
    public static let searchOff = "Search by text in captures is turned off in Kappe settings."
    public static let notesOff = "Text notes are turned off in Kappe settings (Search by text in captures)."
    public static let starredOff = "Starred captures are turned off in Kappe settings."
    public static let allOff = "Reading captures is turned off in Kappe settings."
    public static let onlyStarred = "This capture is not starred, and only starred captures are turned on in Kappe settings."

    /// Whether get_screenshot may return this capture; the sentence to answer with when not.
    public func screenshotRefusal(starredCapture: Bool) -> String? {
        if recent || textSearch { return nil }
        if starred { return starredCapture ? nil : Self.onlyStarred }
        return Self.allOff
    }
}

/// Another app's preferences, read through CFPreferences. kappe-mcp runs from inside Kappe.app, so its main
/// bundle is Kappe's and `UserDefaults(suiteName: "pro.kappe.Kappe")` returns nil there (a suite may not be
/// the process's own bundle id); CFPreferences reads the domain whatever the bundle.
struct Preferences {
    let domain: String

    init(domain: String) {
        self.domain = domain
        CFPreferencesAppSynchronize(domain as CFString)   // the app may have changed a switch a moment ago
    }

    func value(_ key: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }
}
