// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Temporary copies Kappe hands to other apps; removed at launch once a day old.
public enum TemporaryFiles {
    public static let maxAge: TimeInterval = 24 * 60 * 60

    /// The editor's Share: the rendered image is written here for the Share sheet ($TMPDIR/Kappe share/).
    public static var shareFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Kappe share", isDirectory: true)
    }

    /// Removes the files in `folder` last modified more than `maxAge` before `now`. Returns how many.
    @discardableResult
    public static func removeOld(in folder: URL, now: Date = Date(), maxAge: TimeInterval = maxAge) -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return 0 }
        var removed = 0
        for url in urls {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > maxAge, (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}
