// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO

/// What the namer gets for one capture. The image goes along only when the model reads images (S4).
public struct NamingInput: @unchecked Sendable {
    /// All recognised text; the prompt keeps the first `NamingPrompt.textLimit` characters.
    public var text: String
    public var appName: String?
    public var capturedAt: Date
    /// Downscaled to `NamingPrompt.imageLongEdge` on its long edge. CGImage is immutable.
    public var image: CGImage?

    public init(text: String, appName: String?, capturedAt: Date, image: CGImage? = nil) {
        self.text = text
        self.appName = appName
        self.capturedAt = capturedAt
        self.image = image
    }
}

/// The instructions and prompt for automatic names. The same text goes out with or without the image.
public enum NamingPrompt {
    /// Characters of recognised text sent to the model.
    public static let textLimit = 1500
    /// Long edge of the image sent to the model, in pixels.
    public static let imageLongEdge = 768

    public static let instructions = """
        You name and describe screenshots for a screenshot library on a Mac.
        Title: 3 to 7 words, sentence case, no quotes, no period at the end. Say what the screen shows, \
        for example "Checkout form with saved card".
        Description: one or two plain sentences, at most 220 characters, describing the screen for someone \
        who cannot see it.
        Use only what the screenshot, its recognised text and the context show. Never invent names, \
        numbers, dates or facts. If you are not sure what it shows, say what kind of screen it is, for \
        example "Settings window with two toggles".
        Never repeat passwords, keys, card numbers or other secrets.
        """

    /// The text of the prompt: context first, then the recognised text.
    public static func text(for input: NamingInput, hasImage: Bool, timeZone: TimeZone = .current) -> String {
        var lines: [String] = []
        lines.append(hasImage ? "Name and describe the attached screenshot." : "Name and describe a screenshot from its recognised text.")
        lines.append("App: \(appName(input.appName))")
        lines.append("Captured: \(time(input.capturedAt, timeZone: timeZone))")
        let text = truncated(input.text)
        if text.isEmpty {
            lines.append("No text was recognised on the screen.")
        } else {
            lines.append("Text recognised on the screen (may be partial or contain errors):")
            lines.append("\"\"\"\n\(text)\n\"\"\"")
        }
        return lines.joined(separator: "\n")
    }

    /// The first `limit` characters of the recognised text, with blank lines and runs of spaces collapsed.
    public static func truncated(_ text: String, limit: Int = textLimit) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ") }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        guard joined.count > limit else { return joined }
        return String(joined.prefix(limit))
    }

    static func appName(_ name: String?) -> String {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return "unknown" }
        return name
    }

    /// "2026-12-07 11:05 (Monday)", in the Mac's time zone.
    static func time(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm (EEEE)"
        return f.string(from: date)
    }

    /// The capture's image scaled down for the model; nil when it cannot be read.
    public static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: imageLongEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
