// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import KappeCore

@MainActor
@Suite struct SettingsTests {
    func freshDefaults() -> UserDefaults {
        let name = "KappeCoreTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func defaultsMatchTheDesign() {
        let s = Settings(defaults: freshDefaults())
        #expect(s.showInMenuBar && s.copyToClipboard && s.showOnShelf && !s.playSound)
        #expect(s.shelfPosition == .right && s.theme == .system)
        #expect(s.useScreenshotKeys)
        #expect(s.fileFormat == .png && s.cleanupEnabled && s.cleanupAfterDays == 30 && s.recognizeText)
        #expect(s.claudeReadsRecent && s.claudeReadsTextSearch && s.claudeReadsStarred && s.copyForAIMaxSize == 1568)
    }

    @Test func changesPersist() {
        let d = freshDefaults()
        let s = Settings(defaults: d)
        s.playSound = true
        s.shelfPosition = .left
        s.theme = .dark
        s.cleanupAfterDays = 90
        s.copyForAIMaxSize = 2048
        s.automaticNames = false

        let again = Settings(defaults: d)
        #expect(again.playSound && again.shelfPosition == .left && again.theme == .dark)
        #expect(again.cleanupAfterDays == 90 && again.copyForAIMaxSize == 2048 && !again.automaticNames)
        #expect(d.string(forKey: Settings.Key.theme) == "dark")
    }

    @Test func captureSettingsPersist() {
        let d = freshDefaults()
        let s = Settings(defaults: d)
        #expect(s.windowBackground == .none && s.windowPadding == 0 && s.lastRegion == nil)
        s.windowBackground = .wallpaper
        s.windowPadding = 64
        s.lastRegion = LastRegion(displayID: 2, x: 10, y: 20, width: 300, height: 200)
        let again = Settings(defaults: d)
        #expect(again.windowBackground == .wallpaper && again.windowPadding == 64)
        #expect(again.lastRegion == LastRegion(displayID: 2, x: 10, y: 20, width: 300, height: 200))
        d.set(48, forKey: Settings.Key.windowPadding)
        #expect(Settings(defaults: d).windowPadding == 0)
    }

    @Test func invalidStoredValuesFallBack() {
        let d = freshDefaults()
        d.set(45, forKey: Settings.Key.cleanupAfterDays)
        d.set("sideways", forKey: Settings.Key.shelfPosition)
        let s = Settings(defaults: d)
        #expect(s.cleanupAfterDays == 30 && s.shelfPosition == .right)
    }

    @Test func legacySaveFolderKeyIsRead() throws {
        let d = freshDefaults()
        let folder = try temporaryDirectory()
        d.set(folder.path, forKey: "saveFolderPath")
        let s = Settings(defaults: d)
        #expect(s.saveFolder.standardizedFileURL.path == folder.standardizedFileURL.path)
    }
}
