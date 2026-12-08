// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import KappeCore

@Suite struct PlainErrorTests {
    @Test func commonFileErrorsGetPlainWords() throws {
        #expect(PlainError.kind(of: CocoaError(.fileWriteOutOfSpace)) == .diskFull)
        #expect(PlainError.kind(of: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .diskFull)
        #expect(PlainError.kind(of: CocoaError(.fileReadNoSuchFile)) == .fileMissing)
        #expect(PlainError.kind(of: CocoaError(.fileWriteNoPermission)) == .noPermission)
        #expect(PlainError.kind(of: CocoaError(.fileWriteVolumeReadOnly)) == .readOnly)
        #expect(PlainError.kind(of: NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)) == .trashUnavailable)
        #expect(PlainError.message(for: CocoaError(.fileWriteOutOfSpace)) == "The disk is full.")
        // A real one: reading a file that is not there.
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-missing-\(UUID().uuidString).png")
        do {
            _ = try Data(contentsOf: missing)
            Issue.record("read a missing file")
        } catch {
            #expect(PlainError.kind(of: error) == .fileMissing)
        }
        // Wrapped: a POSIX error under another domain.
        let wrapped = NSError(domain: "pro.kappe.test", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(PlainError.kind(of: wrapped) == .diskFull)
        #expect(PlainError.message(for: NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: String(repeating: "a", count: 80)])).count == 60)
    }
}
