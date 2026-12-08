// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeVision
import SwiftUI

@main
struct KappeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar item is an NSStatusItem with a custom panel (MenuBar/MenuPanelController).
        // Settings, onboarding and the permission window are AppKit windows with SwiftUI content,
        // so their titlebar and tab bar can follow the designs (see Windows/KappeWindow.swift).
        // SwiftUI needs one scene; this one never shows.
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    /// Started by macOS at login (not opened by the user).
    private var launchedAsLoginItem = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            #if DEBUG
            // Performance benchmark only (launch arguments, see Debug/Benchmark.swift; Debug builds only).
            if Benchmark.takesOverLaunch() { return }
            #endif
            // One Kappe at a time (e.g. a copy opened from the DMG while the installed one runs): two would
            // register the same shortcuts and write the same index. The one already running stays.
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .first(where: { $0 != .current && !$0.isTerminated }) {
                running.activate()
                NSApp.terminate(nil)
                return
            }
            // ⌘L opens the Library while Kappe is active (Kappe has no menu bar of its own).
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "l" else { return event }
                MainActor.assumeIsolated { LibraryWindowController.shared.show() }
                return nil
            }
            let settings = Settings.shared
            Appearance.apply(settings.theme)
            _ = AppServices.captureStore   // open and migrate the index
            AutomaticNames.shared.start()   // Apple Intelligence availability and automatic names
            NoteCleanupService.shared.start()   // Apple Intelligence clean-up of Text notes
            LibraryServices.shared.start()   // folder rescan and watching, text recognition
            CaptureCoordinator.shared.prewarm()
            if !Benchmark.isActive { ShortcutServices.start() }   // global shortcuts (a benchmark run leaves them to the user's Kappe)
            MenuPanelController.shared.install()
            CopyForAIService.cleanUpAtLaunch()
            if let store = AppServices.captureStore {
                // Recognised text of captures that are gone does not stay in the cache.
                Task.detached(priority: .background) {
                    guard let live = try? await store.liveCaptures() else { return }
                    OCRCache.default.prune(keeping: Set(live.map(\.id)))
                }
            }
            if !Benchmark.isActive { AppUpdater.shared.start() }   // Sparkle; a benchmark run never asks or checks

            if let page = settings.takeOnboardingResumePage() {
                OnboardingWindowController.shared.show(page: page)
            } else if !settings.onboardingCompleted {
                OnboardingWindowController.shared.show(page: 0)
            } else {
                PermissionWindowController.shared.checkAndShowIfNeeded()
                if MenuBarPresence.onLaunch(showInMenuBar: settings.showInMenuBar, onboardingCompleted: true,
                                            launchedAsLoginItem: launchedAsLoginItem) == .showSettings {
                    SettingsWindowController.shared.show()
                }
            }
            #if DEBUG
            Benchmark.startIfRequested()
            #endif
        }
    }

    /// Kappe opened again from Finder, Spotlight or the Dock while running. With the menu bar item
    /// hidden there is no other way in, so Settings opens (General has the switch to show it again).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            let settings = Settings.shared
            if MenuBarPresence.onReopen(showInMenuBar: settings.showInMenuBar,
                                        onboardingCompleted: settings.onboardingCompleted) == .showSettings {
                SettingsWindowController.shared.show()
            }
        }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated {
            ScreenCapturePermission.shared.appDidBecomeActive()
            NativeShortcutStatus.shared.refresh()
            PermissionWindowController.shared.checkAndShowIfNeeded()
        }
    }

    /// Closing the last window must not quit a menu bar app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quit (menu, Sparkle relaunch, log out) keeps what closing would keep: open editors save their edits and the
    /// note being typed is written, then Kappe quits. A save that hangs does not block quitting beyond 5 s.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let editors = EditorWindowController.open.values.filter(\.needsSave)
            let library = LibraryWindowController.created ? LibraryWindowController.shared : nil
            // The Text view's note and the detail pane's capture Note.
            let notes = [library?.noteAutosave, library?.captureNoteAutosave].compactMap { $0 }.filter { $0.pending != nil }
            guard !editors.isEmpty || !notes.isEmpty else { return .terminateNow }
            let reply = QuitReply()
            Task { @MainActor in
                for editor in editors { await editor.session.save() }
                for note in notes { await note.flush() }
                reply.send()
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                reply.send()
            }
            return .terminateLater
        }
    }
}

/// Answers a `.terminateLater` once, whichever comes first: the saves or the time limit.
@MainActor
private final class QuitReply {
    private var sent = false

    func send() {
        guard !sent else { return }
        sent = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}
