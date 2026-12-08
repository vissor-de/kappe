// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import KappeCore

@Suite struct ErrorLoggingTests {
    enum Sample: Error { case first, missing(URL) }

    @Test func summaryHasDomainAndCodeOnly() {
        let path = "/Users/someone/Pictures/Kappe/secret plan.png"
        let error = NSError(domain: NSCocoaErrorDomain, code: 260, userInfo: [
            NSFilePathErrorKey: path, NSLocalizedDescriptionKey: "The file “secret plan.png” couldn’t be opened.",
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 2),
        ])
        #expect(error.logSummary == "NSCocoaErrorDomain 260 (NSPOSIXErrorDomain 2)")
        let swift: Error = Sample.missing(URL(fileURLWithPath: path))
        #expect(!swift.logSummary.contains("secret"))
        #expect(swift.logSummary.hasSuffix(" 0"))   // the case's position, not its value
    }

    /// No source logs an error's description publicly: only `logSummary` may be `.public`.
    @Test func noSourceLogsErrorMessagesPublicly() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()   // app/
        let pattern = try NSRegularExpression(pattern: #"\\\((String\(describing: )?(error|underlying|err)(\.localizedDescription)?\)?, privacy: \.public\)"#)
        var offenders: [String] = []
        for folder in ["App", "Packages", "MCP"] {
            let root = app.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "swift" && !file.path.contains("/.build/") && !file.path.contains("/Tests/") {
                let text = try String(contentsOf: file, encoding: .utf8)
                if pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { offenders.append(file.lastPathComponent) }
                for line in text.split(separator: "\n") where line.contains("Log.error(") && line.contains("\\(error)") {
                    offenders.append(file.lastPathComponent)
                }
            }
        }
        #expect(offenders.isEmpty, "public error messages in \(offenders)")
    }
}
