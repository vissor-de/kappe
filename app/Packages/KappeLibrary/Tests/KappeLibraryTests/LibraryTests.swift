// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore
@testable import KappeLibrary
import Testing

private func calendar(_ tz: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: tz)!
    return c
}

private func date(_ s: String, _ tz: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: tz)!
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f.date(from: s)!
}

private func capture(_ at: Date, app: String? = nil, bundle: String? = nil, starred: Bool = false, onShelf: Bool = false,
                     title: String? = nil, size: (Int, Int) = (100, 100)) -> Capture {
    Capture(fileName: "x.png", relativePath: UUID().uuidString + ".png", createdAt: at, width: size.0, height: size.1, scale: 2,
            sourceAppName: app, sourceBundleId: bundle, title: title, starred: starred, onShelf: onShelf)
}

private let gb = Locale(identifier: "en_GB")

@Suite struct DayGroupingTests {
    @Test func todayYesterdayThenDates() {
        let tz = "Europe/Berlin", cal = calendar(tz)
        let now = date("2026-12-07 11:00:00", tz)
        let items = [
            capture(date("2026-12-07 09:00:00", tz)),
            capture(date("2026-12-06 18:22:00", tz)),
            capture(date("2026-12-03 09:31:00", tz)),
            capture(date("2025-12-31 23:00:00", tz)),
            capture(date("2026-12-07 10:59:00", tz)),
        ]
        let sections = DayGrouping.sections(items, now: now, calendar: cal, locale: gb)
        #expect(sections.map(\.title) == ["Today", "Yesterday", "3 December", "31 December 2025"])
        #expect(sections[0].captures.map(\.createdAt) == [date("2026-12-07 10:59:00", tz), date("2026-12-07 09:00:00", tz)])
    }

    @Test func midnightEdges() {
        let tz = "Europe/Berlin", cal = calendar(tz)
        let now = date("2026-12-07 00:00:30", tz)
        let justAfter = capture(date("2026-12-07 00:00:00", tz))
        let justBefore = capture(date("2026-12-06 23:59:59", tz))
        let sections = DayGrouping.sections([justAfter, justBefore], now: now, calendar: cal, locale: gb)
        #expect(sections.map(\.title) == ["Today", "Yesterday"])
        #expect(sections.map { $0.captures.count } == [1, 1])
    }

    @Test func timeZoneDecidesTheDay() {
        // 23:30 UTC on 6 Dec is already 7 Dec in Berlin and still 6 Dec in New York.
        let instant = date("2026-12-06 23:30:00", "UTC")
        let now = date("2026-12-07 12:00:00", "UTC")
        let berlin = DayGrouping.sections([capture(instant)], now: now, calendar: calendar("Europe/Berlin"), locale: gb)
        let newYork = DayGrouping.sections([capture(instant)], now: now, calendar: calendar("America/New_York"), locale: gb)
        #expect(berlin.map(\.title) == ["Today"])
        #expect(newYork.map(\.title) == ["Yesterday"])
    }

    @Test func daylightSavingDay() {
        // 29 March 2026: Berlin skips 02:00 to 03:00, the day is 23 hours long.
        let tz = "Europe/Berlin", cal = calendar(tz)
        let now = date("2026-03-30 10:00:00", tz)
        let items = [capture(date("2026-03-29 00:30:00", tz)), capture(date("2026-03-29 23:30:00", tz))]
        let sections = DayGrouping.sections(items, now: now, calendar: cal, locale: gb)
        #expect(sections.count == 1)
        #expect(sections[0].title == "Yesterday")
    }

    @Test func stamps() {
        let tz = "Europe/Berlin", cal = calendar(tz)
        let now = date("2026-12-07 11:00:00", tz)
        #expect(DayGrouping.stamp(date("2026-12-07 11:05:32", tz), now: now, calendar: cal, locale: gb) == "Today, 11:05")
        #expect(DayGrouping.stamp(date("2026-12-07 11:05:32", tz), now: now, calendar: cal, locale: gb, seconds: true) == "Today, 11:05:32")
        #expect(DayGrouping.stamp(date("2026-12-06 18:22:00", tz), now: now, calendar: cal, locale: gb) == "Yesterday, 18:22")
        #expect(DayGrouping.stamp(date("2026-12-03 09:31:00", tz), now: now, calendar: cal, locale: gb) == "3 Dec, 09:31")
        // The detail pane's Captured (Ask-light.png: "Wed 3 Dec, 10:12"); today stays "Today".
        #expect(DayGrouping.stamp(date("2026-12-03 09:31:00", tz), now: now, calendar: cal, locale: gb, weekday: true) == "Thu 3 Dec, 09:31")
        #expect(DayGrouping.stamp(date("2026-12-07 11:05:32", tz), now: now, calendar: cal, locale: gb, weekday: true) == "Today, 11:05")
    }
}

@Suite struct LeavingSoonTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

    @Test func olderThanCleanupMinusSevenDays() {
        let rule = LeavingSoon(enabled: true, afterDays: 30, now: now)
        #expect(rule.applies(to: capture(daysAgo(23.01))))
        #expect(!rule.applies(to: capture(daysAgo(22.99))))
        #expect(!rule.applies(to: capture(daysAgo(29), starred: true)))
    }

    @Test func offWhenCleanupIsOff() {
        let rule = LeavingSoon(enabled: false, afterDays: 30, now: now)
        #expect(!rule.applies(to: capture(daysAgo(100))))
    }

    @Test func sevenDayCleanupMeansEveryUnstarredCapture() {
        let rule = LeavingSoon(enabled: true, afterDays: 7, now: now)
        #expect(rule.applies(to: capture(daysAgo(0.01))))
        #expect(!rule.applies(to: capture(daysAgo(3), starred: true)))
    }

    @Test func countsAndFilter() {
        let rule = LeavingSoon(enabled: true, afterDays: 30, now: now)
        let items = [capture(daysAgo(25)), capture(daysAgo(25), starred: true, onShelf: true), capture(daysAgo(1), onShelf: true)]
        let counts = LibraryCounts(items, leavingSoon: rule)
        #expect(counts == { var c = LibraryCounts(); c.all = 3; c.starred = 1; c.onShelf = 2; c.leavingSoon = 1; return c }())
        #expect(items.filter { LibraryFilter.leavingSoon.includes($0, leavingSoon: rule) }.count == 1)
    }

    @Test func sameRuleAsTheCleanup() {
        // On the Shelf, or kept (open in the editor, pinned, an edited note): not leaving, as the cleanup skips them.
        let shelf = capture(daysAgo(40), onShelf: true)
        let open = capture(daysAgo(40))
        let rule = LeavingSoon(enabled: true, afterDays: 30, now: now, kept: [open.id])
        #expect(!rule.applies(to: shelf))
        #expect(!rule.applies(to: open))
        #expect(rule.applies(to: capture(daysAgo(40))))
        let cleanup = CleanupRule(enabled: true, afterDays: 30)
        for days in stride(from: 0.0, through: 60, by: 0.5) {
            let c = capture(daysAgo(days))
            #expect(rule.applies(to: c) == cleanup.isDue(c, kept: [], now: now.addingTimeInterval(7 * 86_400)))
        }
    }
}

@Suite struct AppGroupingTests {
    @Test func groupsByBundleSortedByCount() {
        let t = Date()
        let items = [
            capture(t, app: "Brannow", bundle: "pro.kappe.sample.brannow"),
            capture(t, app: "Fennick", bundle: "pro.kappe.sample.fennick"),
            capture(t, app: "Fennick", bundle: "pro.kappe.sample.fennick"),
            capture(t, app: "Terminal", bundle: "com.apple.Terminal"),
            capture(t, app: "Fennick", bundle: "pro.kappe.sample.fennick"),
            capture(t, app: "Terminal", bundle: "com.apple.Terminal"),
            capture(t),   // no app: left out
        ]
        let groups = AppGrouping.groups(items)
        #expect(groups.map(\.name) == ["Fennick", "Terminal", "Brannow"])
        #expect(groups.map(\.count) == [3, 2, 1])
    }

    @Test func sameBundleDifferentNameIsOneApp() {
        let old = capture(Date(timeIntervalSince1970: 1), app: "Old Name", bundle: "a.b")
        let new = capture(Date(timeIntervalSince1970: 2), app: "New Name", bundle: "a.b")
        let groups = AppGrouping.groups([old, new])
        #expect(groups.count == 1)
        #expect(groups[0].name == "New Name")
        #expect(groups[0].count == 2)
        #expect(LibraryFilter.app(groups[0].key).includes(old, leavingSoon: LeavingSoon(enabled: false, afterDays: 30, now: Date())))
    }

    @Test func tiesSortByName() {
        let t = Date()
        let groups = AppGrouping.groups([capture(t, app: "b", bundle: "b"), capture(t, app: "A", bundle: "a")])
        #expect(groups.map(\.name) == ["A", "b"])
    }
}

@Suite struct ListSortTests {
    let a = capture(Date(timeIntervalSince1970: 300), app: "Tovrin", title: "beta", size: (100, 100))
    let b = capture(Date(timeIntervalSince1970: 200), app: "Fennick", title: "Alpha", size: (300, 300))
    let c = capture(Date(timeIntervalSince1970: 100), app: "Lunesse", title: "gamma", size: (200, 200))
    var all: [Capture] { [c, a, b] }
    func ids(_ s: ListSort) -> [UUID] { s.sorted(all) { $0.title ?? "" }.map(\.id) }

    @Test func standardIsNewestFirst() {
        #expect(ids(.standard) == [a.id, b.id, c.id])
    }

    @Test func columns() {
        #expect(ids(ListSort(column: .name, ascending: true)) == [b.id, a.id, c.id])
        #expect(ids(ListSort(column: .app, ascending: true)) == [b.id, c.id, a.id])
        #expect(ids(ListSort(column: .size, ascending: false)) == [b.id, c.id, a.id])
        #expect(ids(ListSort(column: .captured, ascending: true)) == [c.id, b.id, a.id])
    }

    @Test func headerClicks() {
        var s = ListSort.standard
        s.select(.captured)
        #expect(s == ListSort(column: .captured, ascending: true))
        s.select(.name)
        #expect(s == ListSort(column: .name, ascending: true))
        s.select(.size)
        #expect(s == ListSort(column: .size, ascending: false))
    }

    @Test func tiesKeepNewestFirst() {
        let x = capture(Date(timeIntervalSince1970: 10), app: "Same")
        let y = capture(Date(timeIntervalSince1970: 20), app: "Same")
        #expect(ListSort(column: .app, ascending: true).sorted([x, y]) { _ in "" }.map(\.id) == [y.id, x.id])
    }
}

@Suite struct GridTests {
    @Test func columnsMatchTheDesigns() {
        #expect(GridLayout.columns(for: 672) == 3)    // Library-light.png
        #expect(GridLayout.columns(for: 992) == 3)    // Permission-light.png
        #expect(GridLayout.columns(for: 452) == 2)    // minimum window
        #expect(GridLayout.columns(for: 1400) == 5)
    }

    @Test func arrowsAcrossSections() {
        let s1 = (0..<5).map { _ in UUID() }, s2 = (0..<2).map { _ in UUID() }
        let sections = [s1, s2]
        #expect(GridNavigation.move(from: s1[0], .right, sections: sections, columns: 3) == s1[1])
        #expect(GridNavigation.move(from: s1[2], .right, sections: sections, columns: 3) == s1[3])
        #expect(GridNavigation.move(from: s1[1], .down, sections: sections, columns: 3) == s1[4])
        #expect(GridNavigation.move(from: s1[2], .down, sections: sections, columns: 3) == s1[4])  // shorter last row
        #expect(GridNavigation.move(from: s1[4], .down, sections: sections, columns: 3) == s2[1])
        #expect(GridNavigation.move(from: s2[0], .up, sections: sections, columns: 3) == s1[3])
        #expect(GridNavigation.move(from: s1[0], .up, sections: sections, columns: 3) == s1[0])
        #expect(GridNavigation.move(from: nil, .down, sections: sections, columns: 3) == s1[0])
        #expect(GridNavigation.move(from: s2[1], .right, sections: sections, columns: 3) == s2[1])
    }
}

@MainActor
@Suite struct LibraryModelTests {
    @Test func filtersAndLiveRows() {
        let now = Date()
        let model = LibraryModel(store: nil, cache: .shared, folder: { URL(fileURLWithPath: "/tmp") },
                                 leavingSoon: LeavingSoon(enabled: true, afterDays: 30, now: now))
        let a = capture(now, app: "Fennick", bundle: "f", starred: true)
        let b = capture(now.addingTimeInterval(-60), app: "Brannow", bundle: "s", onShelf: true)
        model.apply([a, b])
        #expect(model.order == [a.id, b.id])
        model.filter = .starred
        #expect(model.order == [a.id])
        model.filter = .app(LibraryFilter.AppKey(bundleID: "s", name: "Brannow"))
        #expect(model.order == [b.id])
        model.apply([a])            // Brannow's only capture was deleted: back to All
        #expect(model.filter == .all)
        #expect(model.counts.all == 1)
    }
}

@MainActor
@Suite struct LibrarySearchTests {
    @Test func searchFiltersWithinTheSidebarFilter() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-lib-\(UUID().uuidString).sqlite")
        let store = CaptureStore(database: try IndexDatabase(url: url))
        let now = Date()
        let a = capture(now, app: "Brannow", bundle: "s", starred: true)
        let b = capture(now.addingTimeInterval(-60), app: "Fennick", bundle: "f")
        let c = capture(now.addingTimeInterval(-120), app: "Fennick", bundle: "f")
        for x in [a, b, c] { try await store.insert(x) }
        try await store.setRecognizedText(id: a.id, "Billing error, invoices")
        try await store.setRecognizedText(id: b.id, "Invoice template")
        let model = LibraryModel(store: store, cache: .shared, folder: { URL(fileURLWithPath: "/tmp") },
                                 leavingSoon: LeavingSoon(enabled: false, afterDays: 30, now: now))
        model.apply(try await store.recent(limit: 10))
        model.query = "invo"
        await model.searchSettled()
        #expect(model.order == [a.id, b.id])
        #expect(model.hit(for: a.id)?.matchedText == true)
        model.filter = .starred
        #expect(model.order == [a.id])
        model.query = ""
        #expect(!model.isSearching)
        #expect(model.order == [a.id])
    }
}

@Suite struct HighlightTests {
    @Test func wordPrefixesIgnoringCaseAndDiacritics() {
        let text = "Rechnung für München, invoices and an Invoice"
        let hits = TextHighlight.ranges(in: text, query: "munch invo").map { String(text[$0]) }
        #expect(hits == ["München", "invoices", "Invoice"])
    }

    @Test func snippetMarkers() {
        let (text, ranges) = TextHighlight.parseSnippet("…load your \u{1}invoices\u{2}. Error")
        #expect(text == "…load your invoices. Error")
        #expect(ranges.map { String(text[$0]) } == ["invoices"])
    }
}

@MainActor
@Suite struct LibraryAskModeTests {
    @Test func askShowsTheAnswersCapturesInOrderAndSelectsTheBestMatch() {
        let now = Date()
        let model = LibraryModel(store: nil, cache: .shared, folder: { URL(fileURLWithPath: "/tmp") },
                                 leavingSoon: LeavingSoon(enabled: true, afterDays: 30, now: now))
        let a = capture(now, app: "Fennick", bundle: "f", starred: true)
        let b = capture(now.addingTimeInterval(-60), app: "Brannow", bundle: "s")
        let c = capture(now.addingTimeInterval(-120), app: "Skelda", bundle: "k")
        model.apply([a, b, c])
        model.filter = .starred
        model.askMode = true
        #expect(model.order.isEmpty && !model.isSearching)
        model.askQuestion = "billing"
        model.ask = AskDisplay(question: "billing", phase: .working)
        #expect(model.order.isEmpty && model.selection.selected.isEmpty)
        // The whole library, not the sidebar filter; unknown (deleted) ids are skipped.
        model.ask = AskDisplay(question: "billing", phase: .answered, answer: "It was Error 500.", ids: [c.id, UUID(), b.id])
        #expect(model.order == [c.id, b.id])
        #expect(model.selection.selected == [c.id] && model.focused?.id == c.id && model.detailOpen)
        model.move(.right, columns: 3, extend: false)
        #expect(model.selection.selected == [b.id])
        // Leaving Ask brings the Library back as it was.
        model.askMode = false
        #expect(model.ask == nil && model.askQuestion.isEmpty)
        #expect(model.order == [a.id])
    }
}

@MainActor
@Suite struct LibraryReloadThrottleTests {
    private func model(_ now: Date) -> LibraryModel {
        LibraryModel(store: nil, cache: .shared, folder: { URL(fileURLWithPath: "/tmp") },
                     leavingSoon: LeavingSoon(enabled: false, afterDays: 30, now: now))
    }

    /// A burst of index updates (text recognised for one capture after another): the first applies at once,
    /// the rest together once 500 ms are up, with the newest rows.
    @Test func burstsApplyAtMostEvery500ms() async throws {
        let now = Date()
        let model = model(now)
        let a = capture(now, app: "Fennick", bundle: "f")
        var rows = [a, capture(now.addingTimeInterval(-60), app: "Brannow", bundle: "s")]
        model.receive(rows)
        #expect(model.appliedCount == 1)
        for i in 0..<20 {
            rows[1].note = "recognised \(i)"
            model.receive(rows)
        }
        #expect(model.appliedCount == 1)
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.appliedCount == 2)
        #expect(model.capture(rows[1].id)?.note == "recognised 19")
        // Quiet for longer than the interval: the next update shows at once (a new capture is not delayed).
        try await Task.sleep(for: .milliseconds(550))
        model.receive([capture(now.addingTimeInterval(10), app: "Tovrin", bundle: "t")] + rows)
        #expect(model.appliedCount == 3)
    }

    @Test func changedRowsOnlyWhenTheCapturesStayTheSame() {
        let now = Date()
        let a = capture(now, app: "Fennick", bundle: "f"), b = capture(now.addingTimeInterval(-60), app: "Brannow", bundle: "s")
        var b2 = b
        b2.starred = true
        #expect(LibraryModel.changedRows(old: [a, b], new: [a, b2]) == [b.id])
        #expect(LibraryModel.changedRows(old: [a, b], new: [a, b]) == [])
        #expect(LibraryModel.changedRows(old: [a, b], new: [a]) == nil)
        #expect(LibraryModel.changedRows(old: [a, b], new: [b, a]) == nil)
    }

    /// The grid redraws only the tiles of changed rows; anything else (new captures, the clock) redraws all.
    @Test func changesAccumulateUntilTaken() {
        let now = Date()
        let model = model(now)
        let a = capture(now, app: "Fennick", bundle: "f")
        let b = capture(now.addingTimeInterval(-60), app: "Brannow", bundle: "s")
        model.apply([a, b])
        #expect(model.takeChanges() == .all)
        var a2 = a, b2 = b
        a2.starred = true
        model.apply([a2, b])
        #expect(model.takeChanges() == .rows([a.id]))
        b2.note = "text"
        model.apply([a2, b2])
        var a3 = a2
        a3.starred = false
        model.apply([a3, b2])
        #expect(model.takeChanges() == .rows([a.id, b.id]))
        model.apply([a3, b2])
        model.refreshClock(leavingSoon: LeavingSoon(enabled: false, afterDays: 30, now: now))
        #expect(model.takeChanges() == .all)
    }
}
