// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Reading and checking tool inputs. Bad input becomes an MCP invalid-params error with a plain message.
public struct ToolArguments: Sendable {
    let values: [String: Value]

    public init(_ values: [String: Value]?) {
        self.values = values ?? [:]
    }

    /// A whole number in `range`, `fallback` when absent. JSON numbers like 5.0 count as whole.
    public func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let value = values[name], !value.isNull else { return fallback }
        let number: Int?
        switch value {
        case let .int(n): number = n
        case let .double(d): number = d.rounded() == d && abs(d) < 1e9 ? Int(d) : nil
        case let .string(s): number = Int(s.trimmingCharacters(in: .whitespaces))
        default: number = nil
        }
        guard let number, range.contains(number) else {
            throw MCPError.invalidParams("\(name) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }

    /// A required, non-empty string.
    public func string(_ name: String) throws -> String {
        guard let text = values[name]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw MCPError.invalidParams("\(name) is required.")
        }
        return text
    }

    /// A capture id (UUID), or with `note`, a note id.
    public func id(_ name: String = "id", note: Bool = false) throws -> UUID {
        let text = try string(name)
        guard let id = UUID(uuidString: text) else {
            throw MCPError.invalidParams(note
                ? "\(name) must be a note id as returned by list_notes or search."
                : "\(name) must be a capture id as returned by list_recent, get_latest, search or list_starred.")
        }
        return id
    }

    /// An optional ISO 8601 date-time ("2026-12-07T11:05:00+01:00") or date ("2026-12-07", local midnight).
    public func date(_ name: String, timeZone: TimeZone = .current) throws -> Date? {
        guard let value = values[name], !value.isNull else { return nil }
        guard let text = value.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
            throw MCPError.invalidParams("\(name) must be an ISO 8601 date, for example 2026-12-07T11:05:00+01:00.")
        }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        day.dateFormat = "yyyy-MM-dd"
        if let date = day.date(from: text) { return date }
        throw MCPError.invalidParams("\(name) must be an ISO 8601 date, for example 2026-12-07T11:05:00+01:00.")
    }
}
