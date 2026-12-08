// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Testing
@testable import KappeShortcuts

@Suite struct NativeStatusTests {
    @Test func allEnabled() {
        let plist: [String: Any] = [
            "28": ["enabled": true, "value": ["parameters": [51, 20, 1179648], "type": "standard"]],
            "30": ["enabled": NSNumber(value: 1)],
            "184": ["enabled": 1],
        ]
        #expect(NativeScreenshotShortcuts.enabledIDs(in: plist) == [28, 30, 184])
        #expect(!NativeScreenshotShortcuts.allOff(in: plist))
    }

    @Test func allDisabled() {
        let plist: [String: Any] = [
            "28": ["enabled": false], "30": ["enabled": NSNumber(value: 0)], "184": ["enabled": 0],
            "29": ["enabled": true],   // ⌃⇧⌘3 (to clipboard) is not one of them
        ]
        #expect(NativeScreenshotShortcuts.enabledIDs(in: plist).isEmpty)
        #expect(NativeScreenshotShortcuts.allOff(in: plist))
    }

    @Test func missingEntriesCountAsEnabled() {
        #expect(NativeScreenshotShortcuts.enabledIDs(in: nil) == [28, 30, 184])
        #expect(NativeScreenshotShortcuts.enabledIDs(in: [:]) == [28, 30, 184])
        let partial: [String: Any] = ["28": ["enabled": false], "30": ["enabled": false]]
        #expect(NativeScreenshotShortcuts.enabledIDs(in: partial) == [184])
        // An entry without an "enabled" flag is enabled too.
        let noFlag: [String: Any] = ["28": ["enabled": false], "30": ["value": [:]], "184": ["enabled": false]]
        #expect(NativeScreenshotShortcuts.enabledIDs(in: noFlag) == [30])
    }

    @Test func readsWithoutWriting() {
        // Reading the live preferences works and never throws; the result depends on this Mac.
        _ = NativeScreenshotShortcuts.nativeStillOn()
    }
}

@Suite struct ShortcutRuleTests {
    let defaults = Dictionary(uniqueKeysWithValues: KappeShortcut.allCases.map { ($0, $0.defaultShortcut) })

    @Test func designDefaultsDoNotConflict() {
        #expect(Set(defaults.values).count == KappeShortcut.allCases.count)
        for item in KappeShortcut.allCases {
            #expect(ShortcutRules.conflict(for: item.defaultShortcut, recording: item, assignments: defaults) == nil)
        }
    }

    @Test func conflictWithAnotherKappeShortcutIsFound() {
        let regionKeys = Shortcut(.four, modifiers: [.shift, .command])
        #expect(ShortcutRules.conflict(for: regionKeys, recording: .measure, assignments: defaults) == .region)
        let pinKeys = Shortcut(.p, modifiers: [.option, .command])
        #expect(ShortcutRules.conflict(for: pinKeys, recording: .window, assignments: defaults) == .pinLastCapture)
    }

    @Test func freeOrClearedShortcutHasNoConflict() {
        let free = Shortcut(.k, modifiers: [.control, .option, .command])
        #expect(ShortcutRules.conflict(for: free, recording: .region, assignments: defaults) == nil)
        var cleared = defaults
        cleared[.region] = nil
        #expect(ShortcutRules.conflict(for: Shortcut(.four, modifiers: [.shift, .command]), recording: .measure,
                                       assignments: cleared) == nil)
    }

    @Test func screenshotKeysAreTheThreeMacOSOnes() {
        #expect(ShortcutRules.isScreenshotKey(KappeShortcut.region.defaultShortcut))
        #expect(ShortcutRules.isScreenshotKey(KappeShortcut.fullScreen.defaultShortcut))
        #expect(ShortcutRules.isScreenshotKey(KappeShortcut.captureOverlay.defaultShortcut))
        #expect(!ShortcutRules.isScreenshotKey(KappeShortcut.window.defaultShortcut))
        #expect(!ShortcutRules.isScreenshotKey(KappeShortcut.scrolling.defaultShortcut))
    }

    @Test func usableNeedsCommandControlOrOption() {
        #expect(ShortcutRules.isUsable(Shortcut(.a, modifiers: [.command])))
        #expect(!ShortcutRules.isUsable(Shortcut(.a, modifiers: [.shift])))
        #expect(!ShortcutRules.isUsable(Shortcut(.a)))
        #expect(ShortcutRules.isUsable(Shortcut(.f5)))
    }

    @MainActor @Test func displayMatchesDesign() {
        #expect(ShortcutRules.display(KappeShortcut.window.defaultShortcut) == "⌥⇧⌘4")
        #expect(ShortcutRules.display(KappeShortcut.scrolling.defaultShortcut) == "⌃⇧⌘4")
        #expect(ShortcutRules.display(KappeShortcut.repeatLastRegion.defaultShortcut) == "⌥⇧⌘R")
        #expect(ShortcutRules.display(KappeShortcut.pickColour.defaultShortcut) == "⌥⌘C")
    }

    @Test func availability() {
        #expect(KappeShortcut.captureRows.map(\.title) == ["Region", "Window", "Full screen", "Scrolling", "Repeat last region"])
        #expect(KappeShortcut.toolRows.map(\.title) == ["Pick colour", "Measure", "Grab text", "Pin last capture"])
        #expect(KappeShortcut.pickColour.isAvailable && KappeShortcut.measure.isAvailable)
        #expect(KappeShortcut.measure.defaultShortcut == Shortcut(.m, modifiers: [.option, .command]))
        #expect([KappeShortcut.grabText, .pinLastCapture].allSatisfy { $0.isAvailable })
        #expect(KappeShortcut.allCases.allSatisfy { $0.isAvailable })   // scrolling capture since Phase 12
    }
}
