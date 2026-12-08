// SPDX-License-Identifier: GPL-3.0-or-later

import CoreText
import Foundation
import Testing
@testable import KappeCore

/// Every label of the capture toolbar and the menu panel fits its button or row, measured in Geist
/// (the app's bundled fonts, registered here from app/App/Fonts) at its real size and weight.
@Suite struct LabelFitTests {
    /// Registers the fonts once per test process. Each test makes its own suite instance and they run in
    /// parallel; registering in every `init` let one test check a font while another was still registering
    /// it, and that test then saw a fallback face (a flaky "Geist-… is not loaded", about 1 run in 15).
    /// A `static let` is initialised exactly once, and every other test waits for it.
    private static let fontsRegistered: Void = {
        let fonts = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Fonts")
        let urls = ["Geist-Regular", "Geist-Medium", "Geist-SemiBold"]
            .filter { !TextMetrics.isAvailable($0) }
            .map { fonts.appendingPathComponent("\($0).ttf") as CFURL }
        if !urls.isEmpty { CTFontManagerRegisterFontsForURLs(urls as CFArray, .process, nil) }
    }()

    init() throws {
        Self.fontsRegistered
        for name in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold"] {
            try #require(TextMetrics.isAvailable(name), "\(name) is not loaded, so widths would be measured in a fallback font")
        }
    }

    @Test func everyModeLabelFitsItsSelectedButton() {
        let m = CaptureToolbarMetrics.self
        for title in m.modeTitles {
            let content = m.iconSize + m.iconGap + m.labelWidth(title)
            let button = m.buttonWidth(label: title, selected: true)
            #expect(button - content >= 2 * m.labelPadding, "\(title): \(content) pt of content in a \(button) pt button")
            #expect(m.labelWidth(title) > 0)
        }
    }

    @Test func longestTimerValueFitsTheTimerButton() {
        let m = CaptureToolbarMetrics.self
        let longest = m.timerValues.map(m.labelWidth).max() ?? 0
        #expect(m.labelWidth("10 s") == longest)
        let button = m.buttonWidth(label: "10 s", selected: false)
        #expect(button >= 2 * m.iconPadding + m.iconSize + m.iconGap + longest)
    }

    @Test func widestToolbarFitsTheSmallestDisplay() {
        // The smallest display Kappe supports is 1024 pt wide; the bar keeps a margin on both sides.
        let width = CaptureToolbarMetrics.widestBarWidth
        #expect(width > 400)
        #expect(width <= 1024 - 2 * 32, "the toolbar is \(width) pt wide at its widest")
    }

    @Test func toolHintBarsFitTheSmallestDisplay() {
        // Measure with "⌥ gap between elements"; colour with "⇧ click keep picking" and its longest format title.
        let m = HintBarMetrics.self
        #expect(m.measureItems.contains { $0.key == "⌥" && $0.text == "gap between elements" })
        #expect(m.measureItems.map(\.key).prefix(2) == ["Hover", "⌥"])
        let colourBars = ["HEX", "RGB", "HSL", "SwiftUI"].map { m.colourItems(format: $0) }
        for items in colourBars {
            #expect(items.map(\.key).prefix(2) == ["Click", "⇧ click"])
            #expect(items[1].text == "keep picking")
        }
        for items in [m.measureItems] + colourBars {
            let width = m.width(items)
            let text = items.map { "\($0.key) \($0.text)" }.joined(separator: "  ")
            #expect(width > 300, "\(text): \(width) pt is too narrow to be real Geist widths")
            #expect(width <= 1024 - 2 * 32, "\(text) is \(width) pt wide")
        }
    }

    @Test func cutoutHintBarFitsTheEditorAtItsMinimumWidth() {
        // The bar sits on the canvas, between the tool rail and the inspector, 16 pt from its sides.
        let m = HintBarMetrics.self, e = EditorLayoutMetrics.self
        #expect(m.cutoutItems.map { "\($0.key) \($0.text)" }
            == ["Hover an object", "Click select", "⇧ click add", "Return remove background", "Esc done"])
        #expect(m.cutoutRows.flatMap { $0 }.map(\.key) == m.cutoutItems.map(\.key))
        #expect(e.minimumCanvasWidth == 522, "860 - 56 rail - 280 inspector - 2 lines, got \(e.minimumCanvasWidth)")
        let room = e.minimumCanvasWidth - 2 * e.canvasMargin
        let oneRow = m.width(m.cutoutItems), twoRows = m.width(rows: m.cutoutRows)
        #expect(oneRow > 400, "\(oneRow) pt is too narrow to be real Geist widths")
        // At the minimum width the two-row form fits; one row fits once the editor is a little wider.
        #expect(twoRows <= room, "two rows are \(twoRows) pt, room \(room) pt")
        #expect(oneRow <= e.canvasWidth(editorWidth: 1280) - 2 * e.canvasMargin, "one row is \(oneRow) pt")
        // The bar's height must not cover much of the canvas at the minimum height either.
        #expect(e.minimumHeight > 400)
    }

    @Test func everyMenuTitleFitsNextToTheLongestShortcut() {
        let m = MenuPanelMetrics.self
        for title in m.titles {
            let room = m.titleRoom(shortcut: m.longestShortcut)
            #expect(m.titleWidth(title) <= room, "\(title) is \(m.titleWidth(title)) pt, room \(room) pt")
            #expect(m.titleWidth(title) <= m.titleRoom(shortcut: nil))
        }
    }

    @Test func measuringIsNotAFallbackGuess() {
        // Geist's "Full screen" at 13 Medium is about 67 pt; a fallback face would differ.
        let width = CaptureToolbarMetrics.labelWidth("Full screen")
        #expect((60...75).contains(width))
    }
}
