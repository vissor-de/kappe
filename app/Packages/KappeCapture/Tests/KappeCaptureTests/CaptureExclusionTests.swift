// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import KappeCapture

/// Every grab leaves out Kappe's own windows (overlay, magnifier, toolbar, toasts, Shelf, pins, panels):
/// by process, so a second copy of Kappe or a renamed build is left out too, and nothing else is.
@Suite struct CaptureExclusionTests {
    struct App { let pid: Int32; let bundle: String }
    let apps = [App(pid: 10, bundle: "pro.kappe.sample.brannow"), App(pid: 42, bundle: "pro.kappe.Kappe"),
                App(pid: 77, bundle: "pro.kappe.sample.fennick")]

    @Test func leavesOutKappeByProcess() {
        let out = CaptureExclusion.excluded(apps, pid: 42, bundleID: nil, processID: \.pid, bundle: \.bundle)
        #expect(out.map(\.pid) == [42])
    }

    @Test func leavesOutKappeEvenWhenTheBundleIDDiffers() {
        let out = CaptureExclusion.excluded(apps, pid: 42, bundleID: "pro.kappe.Kappe.debug", processID: \.pid, bundle: \.bundle)
        #expect(out.map(\.pid) == [42])
    }

    @Test func neverLeavesOutOtherApps() {
        let out = CaptureExclusion.excluded(apps, pid: 42, bundleID: "pro.kappe.Kappe", processID: \.pid, bundle: \.bundle)
        #expect(!out.contains { $0.pid == 10 || $0.pid == 77 })
    }
}
