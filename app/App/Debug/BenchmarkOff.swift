// SPDX-License-Identifier: GPL-3.0-or-later

#if !DEBUG
import AppKit

/// Release builds have no benchmark (Debug/Benchmark.swift is Debug only). The two members the windows ask
/// about are constants here, so those checks fold away.
enum Benchmark {
    static let isActive = false
    @inline(__always) static func conceal(_ window: NSWindow?) {}
}
#endif
