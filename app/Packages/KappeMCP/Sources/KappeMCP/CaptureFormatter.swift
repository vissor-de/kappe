// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// The text block that goes with every capture in a tool result.
public enum CaptureFormatter {
    /// id, time, app, window title (when known), title, the Apple Intelligence title and description
    /// (when made), size, starred, note (when there is one).
    public static func metadata(_ c: Capture, timeZone: TimeZone = .current) -> String {
        var lines = ["id: \(Capture.key(c.id))", "time: \(time(c.createdAt, timeZone: timeZone))"]
        if let app = c.sourceAppName, !app.isEmpty { lines.append("app: \(app)") }
        if let window = c.title, !window.isEmpty { lines.append("window title: \(window)") }
        lines.append("title: \(title(c))")
        if let ai = oneLine(c.aiTitle) { lines.append("ai title: \(ai)") }
        if let ai = oneLine(c.aiDescription) { lines.append("ai description: \(ai)") }
        lines.append("size: \(size(c))")
        lines.append("starred: \(c.starred ? "yes" : "no")")
        if let note = c.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            lines.append("note: \(note.replacingOccurrences(of: "\n", with: " "))")
        }
        return lines.joined(separator: "\n")
    }

    /// ISO 8601 with the Mac's offset: 2026-12-07T11:05:32+01:00.
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = timeZone
        return f.string(from: date)
    }

    /// The title Kappe shows: the window title, else the Apple Intelligence title, else the app,
    /// else the file name without extension.
    public static func title(_ c: Capture) -> String {
        if let t = c.displayTitle { return t }
        if let app = c.sourceAppName, !app.isEmpty { return app }
        return (c.fileName as NSString).deletingPathExtension
    }

    private static func oneLine(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    /// "2880 × 1800 px (1440 × 900 pt at 2x)", or just pixels at 1x.
    public static func size(_ c: Capture) -> String {
        let px = "\(c.width) × \(c.height) px"
        guard c.scale > 1 else { return px }
        let w = Int((Double(c.width) / c.scale).rounded()), h = Int((Double(c.height) / c.scale).rounded())
        let scale = c.scale.rounded() == c.scale ? "\(Int(c.scale))x" : "\(c.scale)x"
        return "\(px) (\(w) × \(h) pt at \(scale))"
    }

    /// A search snippet with its matches in **bold** (Markdown), as plain text otherwise.
    public static func snippet(_ snippet: String) -> String {
        snippet
            .replacingOccurrences(of: String(SearchHit.markStart), with: "**")
            .replacingOccurrences(of: String(SearchHit.markEnd), with: "**")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// A list of captures, one metadata block each, blank lines between.
    public static func list(_ captures: [Capture], heading: String, timeZone: TimeZone = .current) -> String {
        ([heading] + captures.map { metadata($0, timeZone: timeZone) }).joined(separator: "\n\n")
    }
}

/// The text block that goes with every text note in a tool result.
public enum NoteFormatter {
    /// note id, title, time, modified (when edited later), source capture id (when it still has one).
    public static func metadata(_ n: Note, timeZone: TimeZone = .current) -> String {
        var lines = ["note id: \(Capture.key(n.id))", "title: \(n.displayTitle)", "time: \(CaptureFormatter.time(n.createdAt, timeZone: timeZone))"]
        if n.modifiedAt.timeIntervalSince(n.createdAt) >= 1 {
            lines.append("modified: \(CaptureFormatter.time(n.modifiedAt, timeZone: timeZone))")
        }
        if let capture = n.captureID { lines.append("source capture id: \(Capture.key(capture))") }
        if n.aiCleaned { lines.append("cleaned up by Apple Intelligence: yes") }
        return lines.joined(separator: "\n")
    }
}
