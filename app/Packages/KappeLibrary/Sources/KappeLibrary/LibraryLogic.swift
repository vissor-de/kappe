// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// What the Library shows (the sidebar rows).
public enum LibraryFilter: Hashable, Sendable {
    case all, starred, onShelf, leavingSoon
    /// Recognised text (Phase 11). Shown disabled until then.
    case text
    case app(AppKey)

    /// Captures are grouped by bundle id; captures without one by app name.
    public struct AppKey: Hashable, Sendable {
        public let bundleID: String?
        public let name: String
        public init(bundleID: String?, name: String) {
            self.bundleID = bundleID
            self.name = name
        }

        public static func of(_ capture: Capture) -> AppKey? {
            let name = capture.sourceAppName.flatMap { $0.isEmpty ? nil : $0 }
            let bundle = capture.sourceBundleId.flatMap { $0.isEmpty ? nil : $0 }
            guard name != nil || bundle != nil else { return nil }
            return AppKey(bundleID: bundle, name: name ?? bundle ?? "")
        }

        // Same app whatever its display name was at capture time.
        public static func == (a: AppKey, b: AppKey) -> Bool {
            if let x = a.bundleID, let y = b.bundleID { return x == y }
            return a.bundleID == nil && b.bundleID == nil && a.name == b.name
        }

        public func hash(into hasher: inout Hasher) {
            if let bundleID { hasher.combine(bundleID) } else { hasher.combine(name) }
        }
    }

    public func includes(_ capture: Capture, leavingSoon rule: LeavingSoon) -> Bool {
        switch self {
        case .all: true
        case .starred: capture.starred
        case .onShelf: capture.onShelf
        case .leavingSoon: rule.applies(to: capture)
        case .text: false
        case let .app(key): AppKey.of(capture) == key
        }
    }
}

/// Captures the cleanup will move to the Trash within the next 7 days, by the cleanup's own rule
/// (KappeCore.CleanupRule): unstarred, not on the Shelf, not kept (open in the editor, pinned, or
/// with a Text note the user edited), older than the cleanup age minus 7 days. Nothing when cleanup is off.
public struct LeavingSoon: Sendable, Equatable {
    public static let warningDays = CleanupRule.warningDays

    public let rule: CleanupRule
    public let now: Date
    /// Captures the cleanup leaves alone whatever their age.
    public let kept: Set<UUID>

    public var enabled: Bool { rule.enabled }
    public var afterDays: Int { rule.afterDays }

    public init(enabled: Bool, afterDays: Int, now: Date, kept: Set<UUID> = []) {
        rule = CleanupRule(enabled: enabled, afterDays: afterDays)
        self.now = now
        self.kept = kept
    }

    /// Captures created before this moment are leaving soon.
    public var cutoff: Date { rule.leavingSoonCutoff(now: now) }

    public func applies(to capture: Capture) -> Bool {
        rule.leavesSoon(capture, kept: kept, now: now)
    }
}

/// One day of the grid: "Today", "Yesterday", then dates, newest first.
public struct DaySection: Identifiable, Equatable, Sendable {
    public let id: Date          // start of the day in the calendar's time zone
    public let title: String
    public let captures: [Capture]
}

public enum DayGrouping {
    /// `captures` newest first. Days follow `calendar` (its time zone decides where midnight is).
    public static func sections(_ captures: [Capture], now: Date, calendar: Calendar, locale: Locale = .current) -> [DaySection] {
        // Newest first, so one day's captures follow each other: a new day is worked out only when a
        // capture falls outside the current one (Calendar.startOfDay is slow, 10,000 calls took 80 ms).
        let inOrder = zip(captures, captures.dropFirst()).allSatisfy { $0.createdAt >= $1.createdAt }
        let sorted = inOrder ? captures : captures.sorted { $0.createdAt > $1.createdAt }
        var days: [(start: Date, captures: [Capture])] = []
        var dayRange: Range<Date>?
        for capture in sorted {
            if let range = dayRange, range.contains(capture.createdAt) {
                days[days.count - 1].captures.append(capture)
                continue
            }
            let start = calendar.startOfDay(for: capture.createdAt)
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            dayRange = start..<max(end, start.addingTimeInterval(1))
            if let last = days.last, last.start == start {
                days[days.count - 1].captures.append(capture)
            } else {
                days.append((start, [capture]))
            }
        }
        let titles = DayTitles(now: now, calendar: calendar, locale: locale)
        return days.map { DaySection(id: $0.start, title: titles.title(for: $0.start), captures: $0.captures) }
    }

    /// Section titles with one formatter per format instead of one per section.
    struct DayTitles {
        let today: Date
        let yesterday: Date?
        let year: Int
        let calendar: Calendar
        let thisYear: DateFormatter
        let otherYear: DateFormatter

        init(now: Date, calendar: Calendar, locale: Locale) {
            self.calendar = calendar
            today = calendar.startOfDay(for: now)
            yesterday = calendar.date(byAdding: .day, value: -1, to: today)
            year = calendar.component(.year, from: now)
            func formatter(_ template: String) -> DateFormatter {
                let f = DateFormatter()
                f.calendar = calendar
                f.timeZone = calendar.timeZone
                f.locale = locale
                f.setLocalizedDateFormatFromTemplate(template)
                return f
            }
            thisYear = formatter("dMMMM")
            otherYear = formatter("dMMMMy")
        }

        func title(for day: Date) -> String {
            if calendar.isDate(day, inSameDayAs: today) { return "Today" }
            if let yesterday, calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
            return (calendar.component(.year, from: day) == year ? thisYear : otherYear).string(from: day)
        }
    }

    /// "Today", "Yesterday", "3 December" (this year) or "3 December 2025".
    public static func title(for day: Date, now: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let today = calendar.startOfDay(for: now)
        if calendar.isDate(day, inSameDayAs: today) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMMM" : "dMMMMy")
        return formatter.string(from: day)
    }

    /// "Today, 11:05", "Yesterday, 18:22", "3 Dec, 09:31"; with seconds for the detail pane.
    /// `weekday`: an older day reads "Wed 3 Dec" (the detail pane's Captured, Ask-light.png), else "3 Dec".
    public static func stamp(_ date: Date, now: Date, calendar: Calendar, locale: Locale = .current, seconds: Bool = false,
                             weekday: Bool = false) -> String {
        let time = DateFormatter()
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.locale = Locale(identifier: "en_GB_POSIX")
        time.dateFormat = seconds ? "HH:mm:ss" : "HH:mm"
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let dayText: String
        if day == today {
            dayText = "Today"
        } else if calendar.date(byAdding: .day, value: -1, to: today) == day {
            dayText = "Yesterday"
        } else {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = locale
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            f.setLocalizedDateFormatFromTemplate((weekday ? "EEE" : "") + (sameYear ? "dMMM" : "dMMMy"))
            dayText = f.string(from: date)
        }
        return "\(dayText), \(time.string(from: date))"
    }
}

/// One row of the sidebar's Apps section.
public struct AppGroup: Identifiable, Equatable, Sendable {
    public var id: LibraryFilter.AppKey { key }
    public let key: LibraryFilter.AppKey
    public let count: Int
    public var name: String { key.name }
}

public enum AppGrouping {
    /// One group per source app, most captures first, then by name. Captures without an app are left out.
    /// The name shown is the one from the newest capture.
    public static func groups(_ captures: [Capture]) -> [AppGroup] {
        var counts: [LibraryFilter.AppKey: Int] = [:]
        var names: [LibraryFilter.AppKey: (Date, LibraryFilter.AppKey)] = [:]
        for capture in captures {
            guard let key = LibraryFilter.AppKey.of(capture) else { continue }
            counts[key, default: 0] += 1
            if let seen = names[key], seen.0 >= capture.createdAt { continue }
            names[key] = (capture.createdAt, key)
        }
        return counts.map { AppGroup(key: names[$0.key]?.1 ?? $0.key, count: $0.value) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}

/// Sidebar counts.
public struct LibraryCounts: Equatable, Sendable {
    public var all = 0, starred = 0, onShelf = 0, leavingSoon = 0

    public init() {}

    public init(_ captures: [Capture], leavingSoon rule: LeavingSoon) {
        all = captures.count
        for capture in captures {
            if capture.starred { starred += 1 }
            if capture.onShelf { onShelf += 1 }
            if rule.applies(to: capture) { leavingSoon += 1 }
        }
    }
}

/// List view sorting (column headers).
public struct ListSort: Equatable, Sendable {
    public enum Column: Sendable, CaseIterable { case name, app, size, captured }

    public var column: Column
    public var ascending: Bool

    /// Library-list design: Captured, newest first.
    public static let standard = ListSort(column: .captured, ascending: false)

    public init(column: Column, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    /// Clicking a header: the same column flips direction; a new column starts in its natural order
    /// (names and apps A to Z, sizes largest first, dates newest first).
    public mutating func select(_ column: Column) {
        if column == self.column {
            ascending.toggle()
        } else {
            self.column = column
            ascending = column == .name || column == .app
        }
    }

    /// Stable: ties keep newest first. `title` gives the name shown for a capture.
    public func sorted(_ captures: [Capture], title: (Capture) -> String) -> [Capture] {
        let base = captures.sorted { $0.createdAt > $1.createdAt }
        let titles = Dictionary(uniqueKeysWithValues: base.map { ($0.id, title($0)) })
        let rank = Dictionary(uniqueKeysWithValues: base.enumerated().map { ($1.id, $0) })
        return base.sorted { a, b in
            let order: ComparisonResult = switch column {
            case .name: (titles[a.id] ?? "").localizedStandardCompare(titles[b.id] ?? "")
            case .app: (a.sourceAppName ?? "").localizedStandardCompare(b.sourceAppName ?? "")
            case .size: Self.compare(a.width * a.height, b.width * b.height)
            case .captured: Self.compare(a.createdAt, b.createdAt)
            }
            if order == .orderedSame { return rank[a.id]! < rank[b.id]! }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}

/// Arrow keys in the grid: rows run across each day section; up and down keep the column,
/// crossing into the neighbouring section's nearest row.
public enum GridNavigation {
    public enum Direction: Sendable { case left, right, up, down }

    /// `sections` are the ids per day section in display order.
    public static func move(from id: UUID?, _ direction: Direction, sections: [[UUID]], columns: Int) -> UUID? {
        let flat = sections.flatMap { $0 }
        guard !flat.isEmpty, columns > 0 else { return nil }
        guard let id, let s = sections.firstIndex(where: { $0.contains(id) }), let i = sections[s].firstIndex(of: id) else {
            return direction == .up || direction == .left ? flat.last : flat.first
        }
        let row = i / columns, col = i % columns
        switch direction {
        case .left:
            let k = flat.firstIndex(of: id)!
            return flat[max(0, k - 1)]
        case .right:
            let k = flat.firstIndex(of: id)!
            return flat[min(flat.count - 1, k + 1)]
        case .up:
            if row > 0 { return sections[s][(row - 1) * columns + col] }
            guard s > 0 else { return id }
            let prev = sections[s - 1]
            let lastRow = (prev.count - 1) / columns
            return prev[min(prev.count - 1, lastRow * columns + col)]
        case .down:
            let next = (row + 1) * columns + col
            if next < sections[s].count { return sections[s][next] }
            if (row + 1) * columns < sections[s].count { return sections[s].last }   // shorter last row
            guard s + 1 < sections.count else { return id }
            let following = sections[s + 1]
            return following[min(following.count - 1, col)]
        }
    }
}

/// Grid columns: the fewest columns (at least 2) whose tiles are no wider than the widest tile in the
/// designs (320 pt, Permission-light.png at 992 pt of content); 3 columns at the Library design's 672 pt.
public enum GridLayout {
    public static let maxTileWidth: Double = 320
    public static let columnGap: Double = 16

    public static func columns(for width: Double) -> Int {
        var n = 2
        while (width - columnGap * Double(n - 1)) / Double(n) > maxTileWidth { n += 1 }
        return n
    }
}

/// Where the search words appear in a text, for highlighting: each word of the text that starts with
/// one of the query words, ignoring case and diacritics (as the search itself does).
public enum TextHighlight {
    public static func ranges(in text: String, query: String) -> [Range<String.Index>] {
        let terms = FTSQuery.words(query).map(fold)
        guard !terms.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
            guard let word else { return }
            let folded = fold(word)
            if terms.contains(where: { folded.hasPrefix($0) }) { ranges.append(range) }
        }
        return ranges
    }

    /// A snippet from the index: text with the matches between SearchHit's markers.
    public static func parseSnippet(_ snippet: String) -> (text: String, ranges: [Range<String.Index>]) {
        var text = ""
        var offsets: [(Int, Int)] = []
        var count = 0
        for ch in snippet {
            if ch == SearchHit.markStart { offsets.append((count, count)); continue }
            if ch == SearchHit.markEnd { if !offsets.isEmpty { offsets[offsets.count - 1].1 = count }; continue }
            text.append(ch)
            count += 1
        }
        let ranges = offsets.map { start, end -> Range<String.Index> in
            text.index(text.startIndex, offsetBy: start)..<text.index(text.startIndex, offsetBy: end)
        }
        return (text, ranges)
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
