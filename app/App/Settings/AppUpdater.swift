// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import os
import Sparkle

/// App updates with Sparkle (docs/02-architecture.md "Distribution"). The feed, the public EdDSA key
/// and the daily interval are in Info.plist (project.yml). Automatic checks follow Sparkle's own
/// permission prompt on the second launch. Settings › About › "Check for updates" starts a manual check.
///
/// A check that fails (kappe.pro unreachable, no appcast yet) stays quiet when it runs in the
/// background, and shows one plain message when the user asked for it.
@MainActor
final class AppUpdater {
    static let shared = AppUpdater()
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "updates")

    private let driver: QuietUserDriver
    private let updater: SPUUpdater
    private(set) var isStarted = false

    private init() {
        driver = QuietUserDriver(standard: SPUStandardUserDriver(hostBundle: .main, delegate: nil))
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
    }

    func start() {
        guard !isStarted else { return }
        do {
            try updater.start()
            isStarted = true
        } catch {
            Self.log.error("Updater did not start: \(error.logSummary, privacy: .public)")
        }
    }

    var canCheckForUpdates: Bool { isStarted && updater.canCheckForUpdates }

    func checkForUpdates() {
        start()
        guard isStarted else {
            QuietUserDriver.showCheckFailed()
            return
        }
        updater.checkForUpdates()
    }
}

/// Sparkle's standard interface, except for errors: a background check that fails is only logged,
/// and a check the user started shows a plain message instead of Sparkle's technical one.
@MainActor
private final class QuietUserDriver: NSObject, SPUUserDriver {
    private let standard: SPUStandardUserDriver
    private var userInitiated = false

    init(standard: SPUStandardUserDriver) {
        self.standard = standard
    }

    static func showCheckFailed() {
        let alert = NSAlert()
        alert.messageText = "Couldn’t check for updates"
        alert.informativeText = "Kappe could not reach kappe.pro. Try again later."
        alert.addButton(withTitle: "OK")
        WindowPresenter.activateForModal()
        alert.runModal()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        AppUpdater.log.error("Update check failed: \(error.logSummary, privacy: .public)")
        let shown = userInitiated
        userInitiated = false
        standard.dismissUpdateInstallation()
        if shown { Self.showCheckFailed() }
        acknowledgement()
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        userInitiated = true
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        userInitiated = false
        standard.showUpdateFound(with: appcastItem, state: state, reply: reply)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        standard.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        userInitiated = false
        standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        standard.showDownloadInitiated(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        standard.showDownloadDidReceiveData(ofLength: length)
    }

    func showDownloadDidStartExtractingUpdate() {
        standard.showDownloadDidStartExtractingUpdate()
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        standard.showExtractionReceivedProgress(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        standard.showReady(toInstallAndRelaunch: reply)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        standard.showInstallingUpdate(withApplicationTerminated: applicationTerminated,
                                      retryTerminatingApplication: retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() {
        standard.showUpdateInFocus()
    }

    func dismissUpdateInstallation() {
        userInitiated = false
        standard.dismissUpdateInstallation()
    }
}
