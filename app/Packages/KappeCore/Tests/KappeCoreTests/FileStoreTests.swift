// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import KappeCore

@Suite struct FileStoreTests {
    // 2026-12-07 11:05:32 UTC
    let date = Date(timeIntervalSince1970: 1_796_641_532)
    let utc = TimeZone(identifier: "UTC")!

    @Test func nameAndFolderPattern() throws {
        let store = FileStore(folder: try temporaryDirectory(), timeZone: utc)
        #expect(store.baseName(for: date) == "Kappe 2026-12-07 at 11.05.32")
        #expect(store.subfolderPath(for: date) == "2026/12")
    }

    @Test func collisionsGetNumberSuffixes() throws {
        let folder = try temporaryDirectory()
        let store = FileStore(folder: folder, timeZone: utc)
        let first = try store.writePNG(Data([1]), capturedAt: date)
        let second = try store.writePNG(Data([2]), capturedAt: date)
        let third = try store.writePNG(Data([3]), capturedAt: date)

        #expect(first == "2026/12/Kappe 2026-12-07 at 11.05.32.png")
        #expect(second == "2026/12/Kappe 2026-12-07 at 11.05.32 2.png")
        #expect(third == "2026/12/Kappe 2026-12-07 at 11.05.32 3.png")

        // Nothing was overwritten.
        #expect(try Data(contentsOf: folder.appendingPathComponent(first)) == Data([1]))
        #expect(try Data(contentsOf: folder.appendingPathComponent(second)) == Data([2]))
        #expect(try Data(contentsOf: folder.appendingPathComponent(third)) == Data([3]))
    }

    @Test func differentSecondsDoNotCollide() throws {
        let store = FileStore(folder: try temporaryDirectory(), timeZone: utc)
        let a = try store.writePNG(Data([1]), capturedAt: date)
        let b = try store.writePNG(Data([2]), capturedAt: date.addingTimeInterval(1))
        #expect(a == "2026/12/Kappe 2026-12-07 at 11.05.32.png")
        #expect(b == "2026/12/Kappe 2026-12-07 at 11.05.33.png")
    }
}
