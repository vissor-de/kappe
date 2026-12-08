// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

public enum ShelfPosition: String, CaseIterable, Sendable {
    case left, right
}

public enum AppTheme: String, CaseIterable, Sendable {
    case system, light, dark
}

public enum ImageFormat: String, CaseIterable, Sendable {
    case png, jpeg

    public var fileExtension: String { self == .png ? "png" : "jpg" }
}

/// Background behind a window capture (Capture-window.png: None, Light, Dark, Wallpaper).
public enum WindowBackground: String, CaseIterable, Sendable {
    case none, light, dark, wallpaper

    /// Space bar in window mode steps through the options.
    public var next: WindowBackground {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// The last region selection: its display and its rect in display-local points (top-left origin).
public struct LastRegion: Codable, Equatable, Sendable {
    public var displayID: UInt32
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(displayID: UInt32, x: Double, y: Double, width: Double, height: Double) {
        self.displayID = displayID
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// User settings, stored in UserDefaults. Every key is listed in `Settings.Key`.
/// Launch at login is not stored here: its source of truth is SMAppService (see the app target).
@MainActor
@Observable
public final class Settings {
    #if DEBUG
    /// Benchmark runs keep their settings in a suite of their own (see `Paths.benchmarkRoot`, Debug builds only).
    public nonisolated static let benchmarkSuite = "pro.kappe.Kappe.benchmark"
    public static let shared = Paths.benchmarkRoot == nil ? Settings() : Settings(defaults: UserDefaults(suiteName: benchmarkSuite) ?? .standard)
    #else
    public static let shared = Settings()
    #endif

    public enum Key {
        // Onboarding
        public static let onboardingCompleted = "onboarding.completed"
        /// Page to reopen onboarding on after a relaunch (0-based). Removed once used.
        public static let onboardingResumePage = "onboarding.resumePage"
        // General
        public static let showInMenuBar = "general.showInMenuBar"
        public static let copyToClipboard = "general.copyToClipboard"
        public static let showOnShelf = "general.showOnShelf"
        public static let shelfPosition = "general.shelfPosition"
        /// The Shelf hides itself 6 s after a capture (ShelfAutoHide). On by default.
        public static let shelfAutoHide = "general.shelfAutoHide"
        public static let playSound = "general.playSound"
        public static let theme = "general.theme"
        // Shortcuts
        public static let useScreenshotKeys = "shortcuts.useScreenshotKeys"
        // Library
        public static let saveFolderPath = "library.saveFolderPath"
        public static let fileFormat = "library.fileFormat"
        public static let cleanupEnabled = "library.cleanupEnabled"
        public static let cleanupAfterDays = "library.cleanupAfterDays"
        public static let recognizeText = "library.recognizeText"
        // Intelligence
        public static let automaticNames = "intelligence.automaticNames"
        public static let askYourLibrary = "intelligence.askYourLibrary"
        public static let smarterRedaction = "intelligence.smarterRedaction"
        public static let clickToCutOut = "intelligence.clickToCutOut"
        public static let copyWithDescription = "intelligence.copyWithDescription"
        // Claude
        public static let claudeReadsRecent = "claude.readsRecent"
        public static let claudeReadsTextSearch = "claude.readsTextSearch"
        public static let claudeReadsStarred = "claude.readsStarred"
        public static let copyForAIMaxSize = "claude.copyForAIMaxSize"
        // Capture
        public static let windowBackground = "capture.windowBackground"
        public static let windowPadding = "capture.windowPadding"
        public static let lastRegion = "capture.lastRegion"
        /// Colour picker: the copied format (raw value of KappeTools.ColourFormat) and recent colours ("#RRGGBB", newest first).
        public static let colourFormat = "tools.colourFormat"
        public static let colourHistory = "tools.colourHistory"
        /// The system Accessibility prompt was shown once (the first time snapping or measuring needed it).
        public static let accessibilityRequested = "permissions.accessibilityRequested"
        /// The pin hint ("Pinned above every window …") was shown, on the first pin ever.
        public static let pinHintShown = "pins.hintShown"

        /// Step 1 stored the folder under this key; read once as a fallback.
        static let legacySaveFolderPath = "saveFolderPath"
    }

    public static let cleanupDayOptions = CleanupRule.dayOptions
    public static let copyForAIMaxSizeOptions = [1092, 1568, 2048]
    /// Capture-window.png: Padding 0, 32, 64 (points).
    public static let windowPaddingOptions = [0, 32, 64]

    @ObservationIgnored private let defaults: UserDefaults

    // MARK: Onboarding
    public var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) } }

    /// Reads and clears the page onboarding should resume on after a relaunch.
    public func takeOnboardingResumePage() -> Int? {
        guard let page = defaults.object(forKey: Key.onboardingResumePage) as? Int else { return nil }
        defaults.removeObject(forKey: Key.onboardingResumePage)
        return page
    }

    public func setOnboardingResumePage(_ page: Int) {
        defaults.set(page, forKey: Key.onboardingResumePage)
    }

    // MARK: General
    public var showInMenuBar: Bool { didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar) } }
    public var copyToClipboard: Bool { didSet { defaults.set(copyToClipboard, forKey: Key.copyToClipboard) } }
    public var showOnShelf: Bool { didSet { defaults.set(showOnShelf, forKey: Key.showOnShelf) } }
    public var shelfPosition: ShelfPosition { didSet { defaults.set(shelfPosition.rawValue, forKey: Key.shelfPosition) } }
    public var shelfAutoHide: Bool { didSet { defaults.set(shelfAutoHide, forKey: Key.shelfAutoHide) } }
    public var playSound: Bool { didSet { defaults.set(playSound, forKey: Key.playSound) } }
    public var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: Key.theme) } }

    // MARK: Shortcuts
    public var useScreenshotKeys: Bool { didSet { defaults.set(useScreenshotKeys, forKey: Key.useScreenshotKeys) } }

    // MARK: Library
    /// Folder where captures are saved. Always exists after a successful init or change.
    public private(set) var saveFolder: URL
    /// Message from the last failed folder operation, for the UI. Nil when all is well.
    public private(set) var saveFolderError: String?
    public var fileFormat: ImageFormat { didSet { defaults.set(fileFormat.rawValue, forKey: Key.fileFormat) } }
    public var cleanupEnabled: Bool { didSet { defaults.set(cleanupEnabled, forKey: Key.cleanupEnabled) } }
    public var cleanupAfterDays: Int { didSet { defaults.set(cleanupAfterDays, forKey: Key.cleanupAfterDays) } }
    public var recognizeText: Bool { didSet { defaults.set(recognizeText, forKey: Key.recognizeText) } }
    /// The cleanup as set: on/off and the age.
    public var cleanupRule: CleanupRule { CleanupRule(enabled: cleanupEnabled, afterDays: cleanupAfterDays) }

    // MARK: Intelligence (only take effect where Apple Intelligence is available)
    public var automaticNames: Bool { didSet { defaults.set(automaticNames, forKey: Key.automaticNames) } }
    public var askYourLibrary: Bool { didSet { defaults.set(askYourLibrary, forKey: Key.askYourLibrary) } }
    public var smarterRedaction: Bool { didSet { defaults.set(smarterRedaction, forKey: Key.smarterRedaction) } }
    public var clickToCutOut: Bool { didSet { defaults.set(clickToCutOut, forKey: Key.clickToCutOut) } }
    public var copyWithDescription: Bool { didSet { defaults.set(copyWithDescription, forKey: Key.copyWithDescription) } }

    // MARK: Claude
    public var claudeReadsRecent: Bool { didSet { defaults.set(claudeReadsRecent, forKey: Key.claudeReadsRecent) } }
    public var claudeReadsTextSearch: Bool { didSet { defaults.set(claudeReadsTextSearch, forKey: Key.claudeReadsTextSearch) } }
    public var claudeReadsStarred: Bool { didSet { defaults.set(claudeReadsStarred, forKey: Key.claudeReadsStarred) } }
    public var copyForAIMaxSize: Int { didSet { defaults.set(copyForAIMaxSize, forKey: Key.copyForAIMaxSize) } }

    // MARK: Capture
    public var windowBackground: WindowBackground { didSet { defaults.set(windowBackground.rawValue, forKey: Key.windowBackground) } }
    public var windowPadding: Int { didSet { defaults.set(windowPadding, forKey: Key.windowPadding) } }
    public var lastRegion: LastRegion? {
        didSet {
            if let lastRegion, let data = try? JSONEncoder().encode(lastRegion) {
                defaults.set(data, forKey: Key.lastRegion)
            } else {
                defaults.removeObject(forKey: Key.lastRegion)
            }
        }
    }

    public var colourFormat: String { didSet { defaults.set(colourFormat, forKey: Key.colourFormat) } }
    public var colourHistory: [String] { didSet { defaults.set(colourHistory, forKey: Key.colourHistory) } }
    public var accessibilityRequested: Bool { didSet { defaults.set(accessibilityRequested, forKey: Key.accessibilityRequested) } }
    public var pinHintShown: Bool { didSet { defaults.set(pinHintShown, forKey: Key.pinHintShown) } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func int(_ key: String, _ fallback: Int, allowed: [Int]) -> Int {
            let value = defaults.object(forKey: key) as? Int ?? fallback
            return allowed.contains(value) ? value : fallback
        }
        func raw<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let stored = defaults.string(forKey: key), let value = T(rawValue: stored) else { return fallback }
            return value
        }

        onboardingCompleted = bool(Key.onboardingCompleted, false)
        showInMenuBar = bool(Key.showInMenuBar, true)
        copyToClipboard = bool(Key.copyToClipboard, true)
        showOnShelf = bool(Key.showOnShelf, true)
        shelfPosition = raw(Key.shelfPosition, ShelfPosition.right)
        shelfAutoHide = bool(Key.shelfAutoHide, true)
        playSound = bool(Key.playSound, false)
        theme = raw(Key.theme, AppTheme.system)

        useScreenshotKeys = bool(Key.useScreenshotKeys, true)

        fileFormat = raw(Key.fileFormat, ImageFormat.png)
        cleanupEnabled = bool(Key.cleanupEnabled, true)
        cleanupAfterDays = int(Key.cleanupAfterDays, CleanupRule.defaultDays, allowed: Self.cleanupDayOptions)
        recognizeText = bool(Key.recognizeText, true)

        automaticNames = bool(Key.automaticNames, true)
        askYourLibrary = bool(Key.askYourLibrary, true)
        smarterRedaction = bool(Key.smarterRedaction, true)
        clickToCutOut = bool(Key.clickToCutOut, true)
        copyWithDescription = bool(Key.copyWithDescription, true)

        claudeReadsRecent = bool(Key.claudeReadsRecent, true)
        claudeReadsTextSearch = bool(Key.claudeReadsTextSearch, true)
        claudeReadsStarred = bool(Key.claudeReadsStarred, true)
        copyForAIMaxSize = int(Key.copyForAIMaxSize, 1568, allowed: Self.copyForAIMaxSizeOptions)

        windowBackground = raw(Key.windowBackground, WindowBackground.none)
        windowPadding = int(Key.windowPadding, 0, allowed: Self.windowPaddingOptions)
        lastRegion = defaults.data(forKey: Key.lastRegion).flatMap { try? JSONDecoder().decode(LastRegion.self, from: $0) }
        colourFormat = defaults.string(forKey: Key.colourFormat) ?? "hex"
        colourHistory = defaults.stringArray(forKey: Key.colourHistory) ?? []
        accessibilityRequested = defaults.bool(forKey: Key.accessibilityRequested)
        pinHintShown = defaults.bool(forKey: Key.pinHintShown)

        let path = defaults.string(forKey: Key.saveFolderPath) ?? defaults.string(forKey: Key.legacySaveFolderPath)
        if let path, !path.isEmpty {
            saveFolder = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            saveFolder = Paths.defaultSaveFolder
        }
        do {
            try Paths.ensureDirectory(saveFolder)
        } catch {
            saveFolderError = error.localizedDescription
        }
    }

    /// Changes the save folder. Creates it if needed; keeps the old folder if that fails.
    @discardableResult
    public func setSaveFolder(_ url: URL) -> Bool {
        let folder = url.standardizedFileURL
        do {
            try Paths.ensureDirectory(folder)
        } catch {
            saveFolderError = error.localizedDescription
            return false
        }
        saveFolder = folder
        saveFolderError = nil
        defaults.set(folder.path, forKey: Key.saveFolderPath)
        defaults.removeObject(forKey: Key.legacySaveFolderPath)
        return true
    }
}

/// "Show Kappe in the menu bar" off hides the status item. Opening Kappe again (Finder, Spotlight,
/// the Dock) then shows Settings, so the switch can be turned back on; so does a launch by the user
/// (not a launch at login).
public enum MenuBarPresence {
    public enum Action: Equatable, Sendable {
        case none
        case showSettings
    }

    public static func onReopen(showInMenuBar: Bool, onboardingCompleted: Bool) -> Action {
        !showInMenuBar && onboardingCompleted ? .showSettings : .none
    }

    public static func onLaunch(showInMenuBar: Bool, onboardingCompleted: Bool, launchedAsLoginItem: Bool) -> Action {
        !showInMenuBar && onboardingCompleted && !launchedAsLoginItem ? .showSettings : .none
    }
}
