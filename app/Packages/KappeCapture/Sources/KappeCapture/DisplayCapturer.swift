// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Darwin
import os
@preconcurrency import ScreenCaptureKit

/// A still frame of one display, taken before the overlay appears.
public struct FrozenDisplay: @unchecked Sendable {   // CGImage is immutable
    public let displayID: CGDirectDisplayID
    public let image: CGImage
}

/// An on-screen window that window mode can highlight and capture.
public struct ShareableWindow: Sendable, Equatable {
    public let windowID: CGWindowID
    /// Global coordinates in points, top-left origin of the main display (as CGDisplayBounds).
    public let frame: CGRect
    public let appName: String?
    public let bundleID: String?
    public let title: String?
}

/// A window capture: the window's own pixels with transparent corners, no shadow.
public struct WindowShot: @unchecked Sendable {   // CGImage is immutable
    public let image: CGImage
    /// Pixels per point of the display the window is on.
    public let scale: Double
}

public enum CaptureError: Error, Sendable {
    case permissionDenied
    case displayNotFound(CGDirectDisplayID)
    case windowNotFound(CGWindowID)
    case failed(String)
}

/// Takes frozen frames of every display with ScreenCaptureKit at native pixel resolution.
/// The list of displays is cached between captures (fetching it is the slow part) and
/// refreshed when it is missing a display or after `invalidate()`.
///
/// Every grab leaves out every window of the capturing app (`ownPID`, Kappe): the overlay windows are put
/// on screen, transparent, while the frames are taken, and they, the colour loupe, the toolbar, toasts, the
/// Shelf, pins and panels must never end up in a capture, however the window server times their drawing.
public actor DisplayCapturer {
    private var displays: [CGDirectDisplayID: SCDisplay] = [:]
    /// The capturing app as ScreenCaptureKit lists it, cached with the displays.
    private var ownApp: SCRunningApplication?
    private let ownPID: pid_t
    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "capture")

    public init(ownPID: pid_t = getpid()) {
        self.ownPID = ownPID
    }

    /// Fetches the display list ahead of the first capture. Only call with permission granted.
    public func refresh() async throws {
        do {
            var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if Self.own(in: content.applications, pid: ownPID) == nil {
                // Listed only while it has a window on screen; all windows lists every app that has one.
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            }
            displays = Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })
            ownApp = Self.own(in: content.applications, pid: ownPID)
            if ownApp == nil {
                Self.log.error("Capture: ScreenCaptureKit does not list Kappe (pid \(self.ownPID, privacy: .public)); its windows cannot be left out of frames")
            } else {
                Self.log.debug("Capture: frames leave out every Kappe window (pid \(self.ownPID, privacy: .public))")
            }
        } catch {
            throw Self.map(error)
        }
    }

    public func invalidate() {
        displays = [:]
        ownApp = nil
    }

    /// Kappe in a list of applications, by process id.
    static func own(in applications: [SCRunningApplication], pid: pid_t) -> SCRunningApplication? {
        applications.first { $0.processID == pid }
    }

    /// The apps a grab leaves out: Kappe itself, and any app with `bundleID`.
    static func excluded(from applications: [SCRunningApplication], pid: pid_t, bundleID: String?) -> [SCRunningApplication] {
        CaptureExclusion.excluded(applications, pid: pid, bundleID: bundleID, processID: \.processID, bundle: \.bundleIdentifier)
    }

    /// Captures each display at `scale` pixels per point (its backing scale factor), in parallel.
    /// The same frames as `capture(_:)`, each one as soon as it is ready: the overlay shows a display's
    /// window without waiting for the slowest display.
    public nonisolated func frames(_ requests: [(displayID: CGDirectDisplayID, scale: CGFloat)]) -> AsyncThrowingStream<FrozenDisplay, any Error> {
        let requests = requests.map { Request(displayID: $0.displayID, scale: $0.scale) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    _ = try await self.capture(requests.map { ($0.displayID, $0.scale) }) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Request: Sendable {
        let displayID: CGDirectDisplayID
        let scale: CGFloat
    }

    public func capture(_ requests: [(displayID: CGDirectDisplayID, scale: CGFloat)],
                        each: (@Sendable (FrozenDisplay) -> Void)? = nil) async throws -> [FrozenDisplay] {
        if ownApp == nil || requests.contains(where: { displays[$0.displayID] == nil }) { try await refresh() }
        // ScreenCaptureKit's objects are not Sendable; the list is only read by the frame tasks.
        let excluded = Excluded(apps: ownApp.map { [$0] } ?? [])
        // A display ScreenCaptureKit does not list (asleep, just reconnected) is left out: the others still
        // get their frames. Only when none is left does the capture fail.
        let jobs: [(SCDisplay, CGFloat)] = requests.compactMap { request in
            displays[request.displayID].map { ($0, request.scale) }
        }
        if jobs.isEmpty, let first = requests.first { throw CaptureError.displayNotFound(first.displayID) }
        do {
            return try await withThrowingTaskGroup(of: FrozenDisplay.self) { group in
                for (display, scale) in jobs {
                    group.addTask { try await Self.frame(of: display, excluding: excluded.apps, scale: scale) }
                }
                var frames: [FrozenDisplay] = []
                for try await frame in group {
                    each?(frame)
                    frames.append(frame)
                }
                return frames
            }
        } catch let error as CaptureError {
            throw error
        } catch {
            displays = [:]   // a display may have changed; fetch again next time
            throw Self.map(error)
        }
    }

    // MARK: Windows

    /// Apps whose windows are never offered in window mode (they are part of the system UI).
    static let systemBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.screencaptureui",
    ]

    /// On-screen app windows, front to back. Leaves out `excludingPID` (Kappe), the Dock,
    /// the menu bar, the desktop and other system layers.
    public func windows(excludingPID: pid_t) async throws -> [ShareableWindow] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw Self.map(error)
        }
        displays = Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })
        // SCShareableContent has no stacking order; the CGWindowList does (front to back).
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] ?? []).compactMap { $0[kCGWindowNumber] as? CGWindowID }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

        return content.windows
            .filter { window in
                guard window.isOnScreen, window.windowLayer == 0,
                      window.frame.width >= 20, window.frame.height >= 20,
                      let app = window.owningApplication, app.processID != excludingPID,
                      !Self.systemBundleIDs.contains(app.bundleIdentifier) else { return false }
                return rank[window.windowID] != nil
            }
            .sorted { rank[$0.windowID]! < rank[$1.windowID]! }
            .map { window in
                ShareableWindow(windowID: window.windowID, frame: window.frame,
                                appName: window.owningApplication?.applicationName,
                                bundleID: window.owningApplication?.bundleIdentifier,
                                title: window.title)
            }
    }

    /// Captures one window with its own content only (windows behind it are not included),
    /// transparent rounded corners, no shadow.
    public func captureWindow(_ windowID: CGWindowID) async throws -> WindowShot {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw CaptureError.windowNotFound(windowID)
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let config = SCStreamConfiguration()
            config.width = Int((filter.contentRect.width * scale).rounded())
            config.height = Int((filter.contentRect.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            config.ignoreShadowsSingleWindow = true
            config.shouldBeOpaque = false
            config.backgroundColor = .clear
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return WindowShot(image: image, scale: Double(scale))
        } catch let error as CaptureError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    /// A fresh frame of one display now (for the timer and Repeat Last Region), leaving out
    /// every window of the app with `excludingBundleID` (Kappe's countdown).
    public func captureDisplayNow(_ displayID: CGDirectDisplayID, scale: CGFloat, excludingBundleID: String?) async throws -> FrozenDisplay {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            displays = Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })
            guard let display = displays[displayID] else { throw CaptureError.displayNotFound(displayID) }
            let excluded = Self.excluded(from: content.applications, pid: ownPID, bundleID: excludingBundleID)
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            return try await Self.frame(display: display, filter: filter, scale: scale)
        } catch let error as CaptureError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    /// Repeated captures of one region of a display (scrolling capture), leaving out every window of
    /// the app with `excludingBundleID` (Kappe's frame, preview and hint). `rect` is in display-local
    /// points, top-left origin; frames come at `scale` pixels per point.
    public func regionCapture(_ displayID: CGDirectDisplayID, rect: CGRect, scale: CGFloat,
                              excludingBundleID: String?) async throws -> RegionCapture {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            displays = Dictionary(uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) })
            guard let display = displays[displayID] else { throw CaptureError.displayNotFound(displayID) }
            let excluded = Self.excluded(from: content.applications, pid: ownPID, bundleID: excludingBundleID)
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            return RegionCapture(filter: filter, rect: rect, scale: scale)
        } catch let error as CaptureError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    /// The frozen frame of a display without the windows of `excluding` (Kappe's).
    private static func frame(of display: SCDisplay, excluding: [SCRunningApplication], scale: CGFloat) async throws -> FrozenDisplay {
        let filter = SCContentFilter(display: display, excludingApplications: excluding, exceptingWindows: [])
        return try await frame(display: display, filter: filter, scale: scale)
    }

    private static func configuration(display: SCDisplay, scale: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = Int((CGFloat(display.width) * scale).rounded())
        config.height = Int((CGFloat(display.height) * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        return config
    }

    private static func frame(display: SCDisplay, filter: SCContentFilter, scale: CGFloat) async throws -> FrozenDisplay {
        let config = configuration(display: display, scale: scale)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return FrozenDisplay(displayID: display.displayID, image: image)
    }

    static func map(_ error: Error) -> CaptureError {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue {
            return .permissionDenied
        }
        return .failed(ns.localizedDescription)
    }
}

/// Which apps a grab leaves out, apart from ScreenCaptureKit's types (so it can be tested).
enum CaptureExclusion {
    static func excluded<App>(_ apps: [App], pid: pid_t, bundleID: String?,
                              processID: (App) -> pid_t, bundle: (App) -> String) -> [App] {
        apps.filter { processID($0) == pid || (bundleID != nil && bundle($0) == bundleID) }
    }
}

/// Apps to leave out of a frame, handed to the parallel frame tasks (read only).
private struct Excluded: @unchecked Sendable {
    let apps: [SCRunningApplication]
}

/// One region of a display, captured again and again with SCScreenshotManager (about 8 times a second
/// during a scrolling capture). The filter and configuration are made once.
public final class RegionCapture: @unchecked Sendable {   // immutable after init
    private let filter: SCContentFilter
    private let config: SCStreamConfiguration
    /// Size of each frame in pixels.
    public let pixelSize: CGSize

    init(filter: SCContentFilter, rect: CGRect, scale: CGFloat) {
        self.filter = filter
        // Whole pixels: the frame then maps 1:1 to the display's pixels.
        let r = CGRect(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale,
                       width: (rect.width * scale).rounded() / scale, height: (rect.height * scale).rounded() / scale)
        pixelSize = CGSize(width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
        let config = SCStreamConfiguration()
        config.sourceRect = r
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.showsCursor = false
        config.captureResolution = .best
        self.config = config
    }

    public func frame() async throws -> CGImage {
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw DisplayCapturer.map(error)
        }
    }
}
