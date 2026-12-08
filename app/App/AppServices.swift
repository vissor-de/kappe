// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCore
import OSLog

/// App-wide services created once at launch.
@MainActor
enum AppServices {
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "app")

    /// The capture index, opened and migrated on first use (at launch). Nil if it could not open.
    static let captureStore: CaptureStore? = {
        do {
            return CaptureStore(database: try IndexDatabase.openDefault())
        } catch {
            log.error("Could not open index: \(error.logSummary, privacy: .public)")
            return nil
        }
    }()
}
