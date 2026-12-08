// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// A question turned into a search: keywords for FTS (stop words out, prefix on the last one), a date
/// range from time words ("today", "last week", "in December") and apps named in the question.
public struct AskQuery: Sendable, Equatable {
    public var keywords: [String]
    /// From (inclusive) and to (exclusive), in the user's calendar and time zone.
    public var from: Date?
    public var to: Date?
    /// App names as stored in the index.
    public var apps: [String]

    /// The FTS5 expression: quoted keywords joined by OR, the last one a prefix. Nil without keywords.
    public var match: String? {
        guard !keywords.isEmpty else { return nil }
        return keywords.enumerated().map { index, word in
            let quoted = "\"\(word.replacingOccurrences(of: "\"", with: "\"\""))\""
            return index == keywords.count - 1 ? quoted + "*" : quoted
        }.joined(separator: " OR ")
    }

    public var isEmpty: Bool { keywords.isEmpty && from == nil && to == nil && apps.isEmpty }

    public static func parse(_ question: String, appNames: [String], now: Date = Date(), calendar: Calendar = .current) -> AskQuery {
        var words = FTSQuery.words(question.lowercased())

        // Apps: longest names first, matched as whole words ("Pellith Studio Code" before "Code").
        var apps: [String] = []
        for name in appNames.sorted(by: { $0.count > $1.count }) {
            let nameWords = FTSQuery.words(name.lowercased())
            guard !nameWords.isEmpty, let start = find(nameWords, in: words) else { continue }
            apps.append(name)
            words.removeSubrange(start..<start + nameWords.count)
        }

        // Time words.
        var range: (Date, Date)?
        if let (r, start, count) = timeRange(in: words, now: now, calendar: calendar) {
            range = r
            words.removeSubrange(start..<start + count)
        }

        var keywords: [String] = []
        for word in words where !stopWords.contains(word) && (word.count > 1 || word.allSatisfy(\.isNumber)) && !keywords.contains(word) {
            keywords.append(word)
        }
        return AskQuery(keywords: keywords, from: range?.0, to: range?.1, apps: apps)
    }

    static func find(_ needle: [String], in words: [String]) -> Int? {
        guard needle.count <= words.count else { return nil }
        for i in 0...(words.count - needle.count) where Array(words[i..<i + needle.count]) == needle { return i }
        return nil
    }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                         "october", "november", "december"]
    static let shortMonths = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// The first time phrase: its range, where it starts in `words` and how many words it takes.
    static func timeRange(in words: [String], now: Date, calendar: Calendar) -> ((Date, Date), Int, Int)? {
        let today = calendar.startOfDay(for: now)
        func days(_ start: Date, _ n: Int) -> (Date, Date) { (start, calendar.date(byAdding: .day, value: n, to: start)!) }
        func interval(_ unit: Calendar.Component, offset: Int) -> (Date, Date)? {
            guard let base = calendar.date(byAdding: unit, value: offset, to: now),
                  let i = calendar.dateInterval(of: unit, for: base) else { return nil }
            return (i.start, i.end)
        }
        for (i, word) in words.enumerated() {
            let next = i + 1 < words.count ? words[i + 1] : nil
            switch word {
            case "today": return (days(today, 1), i, 1)
            case "yesterday": return (days(calendar.date(byAdding: .day, value: -1, to: today)!, 1), i, 1)
            case "this", "last":
                let offset = word == "this" ? 0 : -1
                let unit: Calendar.Component? = switch next {
                case "week": .weekOfYear
                case "month": .month
                case "year": .year
                default: nil
                }
                if let unit, let r = interval(unit, offset: offset) { return (r, i, 2) }
            default:
                // "December", "in December", "in Dec"; plain "may" only after "in".
                let index = months.firstIndex(of: word) ?? shortMonths.firstIndex(of: word)
                guard let index else { continue }
                let afterIn = i > 0 && words[i - 1] == "in"
                if word == "may" && !afterIn { continue }
                if shortMonths.contains(word) && word != "may" && !afterIn { continue }
                if let r = monthRange(index + 1, now: now, calendar: calendar) {
                    return afterIn ? (r, i - 1, 2) : (r, i, 1)
                }
            }
        }
        return nil
    }

    /// The most recent `month` not in the future: this year's if it has begun, else last year's.
    static func monthRange(_ month: Int, now: Date, calendar: Calendar) -> (Date, Date)? {
        let current = calendar.dateComponents([.year, .month], from: now)
        guard let year = current.year, let thisMonth = current.month else { return nil }
        let y = month <= thisMonth ? year : year - 1
        guard let start = calendar.date(from: DateComponents(year: y, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
        return (start, end)
    }

    /// English stop words, question words and words every capture shares ("screenshot").
    static let stopWords: Set<String> = [
        "a", "about", "above", "after", "again", "all", "am", "an", "and", "any", "are", "as", "at", "be", "because",
        "been", "before", "being", "between", "both", "but", "by", "can", "could", "did", "do", "does", "doing", "down",
        "during", "each", "few", "for", "from", "further", "had", "has", "have", "having", "he", "her", "here", "hers",
        "him", "his", "how", "i", "if", "in", "into", "is", "it", "its", "itself", "just", "me", "more", "most", "my",
        "myself", "no", "nor", "not", "now", "of", "off", "on", "once", "only", "or", "other", "our", "ours", "out",
        "over", "own", "same", "she", "should", "so", "some", "such", "than", "that", "the", "their", "theirs", "them",
        "then", "there", "these", "they", "this", "those", "through", "to", "too", "under", "until", "up", "very", "was",
        "we", "were", "what", "when", "where", "which", "while", "who", "whom", "why", "will", "with", "would", "you",
        "your", "yours", "s", "t", "don", "ago", "last", "next", "week", "month", "year", "day",
        // asking words
        "show", "find", "get", "give", "tell", "see", "saw", "seen", "look", "looked", "looking", "remember", "please",
        "took", "take", "taken", "had", "got", "one", "ones", "thing", "things", "something", "anything",
        // every capture is one
        "screenshot", "screenshots", "capture", "captures", "captured", "screen", "screens", "shot", "shots", "image", "images",
    ]
}
