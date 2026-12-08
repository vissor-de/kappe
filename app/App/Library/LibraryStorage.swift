// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// Capture count and folder size, shown the same way in Settings › Library and the Library's storage card.
enum LibraryStorage {
    struct Usage: Equatable {
        var count = 0
        var bytes: Int64 = 0
    }

    static func load(folder: URL, store: CaptureStore?) async -> Usage {
        let count = (try? await store?.count()) ?? 0
        let bytes = await Task.detached(priority: .utility) { folderSize(folder) }.value
        return Usage(count: count, bytes: bytes)
    }

    /// "1,248 captures", "1 capture".
    static func countText(_ count: Int) -> String {
        "\(count.formatted(.number)) \(count == 1 ? "capture" : "captures")"
    }

    /// "2.4 GB", "0 KB" (Library-empty-light.png).
    static func sizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]   // never "0 bytes"
        return formatter.string(fromByteCount: bytes)
    }

    nonisolated static func folderSize(_ folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
