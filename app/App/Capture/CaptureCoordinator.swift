// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import ImageIO
import KappeCapture
import KappeCore
import OSLog

/// Starts captures: waits for the menu to close, takes frozen frames of every display, shows the
/// overlay in the requested mode, runs the self-timer, and saves the result.
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "capture")

    private let capturer = DisplayCapturer()
    private var session: CaptureSession?
    private var countdown: CountdownController?
    /// The scrolling state after a scrolling capture's region is selected.
    private var scrolling: ScrollingCapture?
    private var busy = false
    /// The self-timer stays as set for the rest of the app run (T in the overlay changes it).
    var timer: CaptureTimer = .off
    /// Last app other than Kappe that was active, for when Kappe itself is in front.
    private var lastOtherApp: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                            object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app.processIdentifier != getpid() { CaptureCoordinator.shared.lastOtherApp = app }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let coordinator = CaptureCoordinator.shared
                Task { await coordinator.capturer.invalidate() }
                coordinator.session?.cancel()   // the frozen frames no longer match the displays
                coordinator.scrolling?.endKeepingWhatWasStitched()
            }
        })
    }

    /// Fetches the display list early so the first capture is fast. Needs permission, so it
    /// never triggers the system prompt.
    func prewarm() {
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { lastOtherApp = app }
        CaptureSession.prewarmToolbar()
        OverlayWindowPool.shared.prepare()
        guard CGPreflightScreenCaptureAccess() else { return }
        let capturer = capturer
        Task {
            do { try await capturer.refresh() } catch {
                Self.log.error("Prewarm failed: \(error.logSummary, privacy: .public)")
            }
        }
    }

    // MARK: Entry points (menu and global shortcuts)
    // `viaHotkey`: no menu was open, so the wait for the menu fade is skipped.

    func startRegionCapture(viaHotkey: Bool = false) { start(mode: .region, viaHotkey: viaHotkey) }
    func startWindowCapture(viaHotkey: Bool = false) { start(mode: .window, viaHotkey: viaHotkey) }
    /// ⌃⇧⌘4: the overlay in scrolling mode (Scrolling.png); the region is selected as in region mode.
    func startScrollingCapture(viaHotkey: Bool = false) { start(mode: .scrolling, viaHotkey: viaHotkey) }

    /// ⇧⌘5: the capture overlay with its mode toolbar, region mode selected.
    func startOverlay(viaHotkey: Bool = false) { start(mode: .region, viaHotkey: viaHotkey) }

    /// The colour picker: the overlay on frozen frames in colour mode (Tool-colour.png).
    func startColourPicker(viaHotkey: Bool = false) { start(mode: .colour, viaHotkey: viaHotkey) }

    /// The measure tool: the overlay on frozen frames in measure mode (Tool-measure.png).
    func startMeasure(viaHotkey: Bool = false) { start(mode: .measure, viaHotkey: viaHotkey) }

    /// Grab text: the overlay on frozen frames in text mode (Tool-text.png).
    func startGrabText(viaHotkey: Bool = false) { start(mode: .text, viaHotkey: viaHotkey) }

    /// One display: captured at once. More: the overlay highlights the display under the cursor.
    func startScreenCapture(viaHotkey: Bool = false) {
        start(mode: .fullScreen, captureSingleDisplay: NSScreen.screens.count == 1, viaHotkey: viaHotkey)
    }

    /// Captures the stored region at once; if its display is gone, starts a normal region capture.
    func repeatLastRegion(viaHotkey: Bool = false) {
        guard !isRunning else { return }
        let sizes = Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { s in s.displayID.map { ($0, s.frame.size) } })
        switch RepeatRegion.plan(for: Settings.shared.lastRegion, displays: sizes) {
        case .selectRegion:
            start(mode: .region, viaHotkey: viaHotkey)
        case let .capture(displayID, rect):
            busy = true
            let source = currentSourceApp()
            Task {
                defer { busy = false }
                await waitForMenusToClose(viaHotkey: viaHotkey)
                guard ensurePermission() else { return }
                await perform(.region(displayID: displayID, rect: rect), source: source)
            }
        }
    }

    private var isRunning: Bool { busy || session != nil || countdown != nil || scrolling != nil }

    /// A capture overlay, self-timer or scrolling capture is on screen: the Apple Intelligence backfill waits.
    var isOverlayOpen: Bool { session != nil || countdown != nil || scrolling != nil }

    // MARK: Overlay

    private func start(mode: CaptureMode, captureSingleDisplay: Bool = false, viaHotkey: Bool = false) {
        guard !isRunning else { return }
        busy = true
        let start = ContinuousClock.now
        let source = currentSourceApp()

        Task {
            defer { busy = false }
            await waitForMenusToClose(viaHotkey: viaHotkey)
            let menuClosed = ContinuousClock.now
            guard ensurePermission() else { return }

            let screens = NSScreen.screens.compactMap { screen -> (NSScreen, CGDirectDisplayID)? in
                screen.displayID.map { (screen, $0) }
            }
            let capturer = capturer
            let requests = screens.map { (displayID: $0.1, scale: $0.0.backingScaleFactor) }
            func display(_ frame: FrozenDisplay) -> CaptureSession.Display? {
                guard let screen = screens.first(where: { $0.1 == frame.displayID })?.0 else { return nil }
                return CaptureSession.Display(screen: screen, displayID: frame.displayID, image: frame.image,
                                              origin: CGDisplayBounds(frame.displayID).origin)
            }

            if captureSingleDisplay {
                do {
                    guard let frame = try await capturer.capture(requests).first, let only = display(frame) else {
                        Self.log.error("Capture: no display frames")
                        return
                    }
                    let scale = SelectionGeometry.scale(displaySize: only.size,
                                                        imageSize: CGSize(width: only.image.width, height: only.image.height))
                    save(only.image, scale: scale, source: source, region: nil, displayID: only.displayID)
                } catch {
                    handle(error, context: "frames")
                }
                return
            }

            // Each display's overlay shows as soon as its own frame arrives (the frames are taken in parallel).
            var session: CaptureSession?
            var firstVisible: ContinuousClock.Instant?
            var steps: [String] = []
            OverlayWindowPool.shared.stage()
            do {
                for try await frame in capturer.frames(requests) {
                    let arrived = ContinuousClock.now
                    defer { steps.append("\(Self.ms(arrived - start))+\(Self.ms(ContinuousClock.now - arrived))") }
                    guard let shown = display(frame) else { continue }
                    if let session {
                        guard self.session === session else { break }   // closed (Esc, display change) meanwhile
                        session.add(shown)
                    } else {
                        let new = CaptureSession(displays: [shown], mode: mode, timer: timer, source: source) { outcome in
                            self.finish(outcome)
                        }
                        session = new
                        self.session = new
                        new.show()
                        firstVisible = ContinuousClock.now
                    }
                }
            } catch {
                if session == nil {
                    OverlayWindowPool.shared.unstage()
                    handle(error, context: "frames")
                    return
                }
                Self.log.error("Capture: a display frame failed: \(error.logSummary, privacy: .public)")
            }
            OverlayWindowPool.shared.unstage()
            guard let session, let firstVisible else {
                Self.log.error("Capture: no display frames")
                return
            }
            let allVisible = ContinuousClock.now
            #if DEBUG
            BenchmarkProbe.fire(.overlayVisible(firstVisible - start))
            BenchmarkProbe.fire(.overlayAllVisible(allVisible - start))
            #endif
            Self.log.notice("""
                Overlay (\(String(describing: mode), privacy: .public), \(viaHotkey ? "hotkey" : "menu", privacy: .public)) visible \(Self.ms(firstVisible - start), privacy: .public) ms after action, \
                on all \(session.displays.count, privacy: .public) display(s) \(Self.ms(allVisible - start), privacy: .public) ms \
                (menu closed \(Self.ms(menuClosed - start), privacy: .public) ms; frame arrived+shown \(steps.joined(separator: ", "), privacy: .public))
                """)

            // The window list (window mode, snapping) is fetched after the frames: asked for at the same
            // time, it slowed the frames, which the overlay waits for. It arrives just after the overlay shows.
            guard mode != .colour, mode != .measure, mode != .text, self.session === session else { return }
            do {
                let list = try await capturer.windows(excludingPID: getpid())
                session.shareableWindows = list
            } catch {
                Self.log.error("Capture: window list failed: \(error.logSummary, privacy: .public)")
            }
        }
    }

    private func finish(_ outcome: CaptureOutcome) {
        guard let session else { return }
        self.session = nil
        defer { if countdown == nil, scrolling == nil { AutomaticNames.shared.overlayClosed() } }
        timer = session.timer
        let source = session.source

        switch outcome {
        case .cancelled:
            break
        case let .copied(title, value, displayID):
            CaptureToast.shared.show(.copied(title: title, value: value), on: Self.screen(displayID))
        case let .grabText(image, selection, displayID):
            let screen = Self.screen(displayID)
            TextGrabController.shared.recognize(image, selection: selection, on: screen,
                                                scale: Double(screen?.backingScaleFactor ?? 2), source: source)
        case let .frozen(image, scale, region, displayID):
            save(image, scale: scale, source: source, region: region, displayID: displayID)
        case let .scrolling(displayID, rect):
            guard let screen = Self.screen(displayID) else { return }
            let scale = Double(screen.backingScaleFactor)
            let scrolling = ScrollingCapture(
                screen: screen, displayID: displayID, rect: rect, capturer: capturer,
                onFinish: { [weak self] image in
                    self?.scrolling = nil
                    AutomaticNames.shared.overlayClosed()
                    if let image { self?.save(image.image, scale: scale, source: source, region: nil, displayID: displayID) }
                },
                onError: { [weak self] error in self?.handle(error, context: "scrolling") })
            self.scrolling = scrolling
            scrolling.start()
        case let .target(target, seconds):
            guard seconds > 0 else {
                Task { await perform(target, source: source) }
                return
            }
            let countdown = CountdownController(
                seconds: seconds, caption: target.countdownCaption, targetScreen: Self.screen(for: target),
                onFire: { [weak self] in
                    self?.countdown = nil
                    Task { await self?.perform(target, source: source) }
                },
                onCancel: { [weak self] in self?.countdown = nil })
            self.countdown = countdown
            countdown.start()
        }
    }

    // MARK: Fresh captures (window, timer, repeat)

    private func perform(_ target: CaptureTarget, source: SourceApp?) async {
        do {
            switch target {
            case let .region(displayID, rect):
                guard let screen = Self.screen(displayID) else { throw CaptureError.displayNotFound(displayID) }
                let frame = try await capturer.captureDisplayNow(displayID, scale: screen.backingScaleFactor,
                                                                 excludingBundleID: Bundle.main.bundleIdentifier)
                let imageSize = CGSize(width: frame.image.width, height: frame.image.height)
                guard let pixels = SelectionGeometry.pixelRect(for: rect, displaySize: screen.frame.size, imageSize: imageSize),
                      let cropped = frame.image.cropping(to: pixels) else {
                    Self.log.error("Capture: empty crop for \(String(describing: rect), privacy: .public)")
                    return
                }
                save(cropped, scale: SelectionGeometry.scale(displaySize: screen.frame.size, imageSize: imageSize),
                     source: source, region: RepeatRegion.lastRegion(displayID: displayID, rect: rect), displayID: displayID)

            case let .display(displayID):
                guard let screen = Self.screen(displayID) else { throw CaptureError.displayNotFound(displayID) }
                let frame = try await capturer.captureDisplayNow(displayID, scale: screen.backingScaleFactor,
                                                                 excludingBundleID: Bundle.main.bundleIdentifier)
                save(frame.image, scale: SelectionGeometry.scale(displaySize: screen.frame.size,
                                                                 imageSize: CGSize(width: frame.image.width, height: frame.image.height)),
                     source: source, region: nil, displayID: displayID)

            case let .window(window):
                let shot = try await capturer.captureWindow(window.windowID)
                let settings = Settings.shared
                let background = settings.windowBackground
                let padding = settings.windowPadding
                let wallpaperURL = background == .wallpaper ? Self.wallpaperURL(for: window) : nil
                let composed = try await Task.detached(priority: .userInitiated) { () -> FrozenImage in
                    let wallpaper = wallpaperURL.flatMap { Self.loadImage($0, maxPixels: max(shot.image.width, shot.image.height) * 2) }
                    guard let image = WindowComposer.compose(window: shot.image, scale: shot.scale, background: background,
                                                             padding: padding, wallpaper: wallpaper) else {
                        throw CaptureError.failed("Could not compose the window background")
                    }
                    return FrozenImage(image)
                }.value
                if background == .wallpaper, wallpaperURL == nil {
                    Self.log.notice("Window capture: no wallpaper image found, used Dark")
                }
                // The window's own app, not the app in front before the capture.
                let windowSource = SourceApp(name: window.appName, bundleID: window.bundleID)
                save(composed.image, scale: shot.scale, source: windowSource, region: nil,
                     displayID: Self.screen(containing: window.frame)?.displayID)
            }
        } catch {
            handle(error, context: "fresh capture")
        }
    }

    // MARK: Saving

    /// `displayID`: where the capture happened; the Shelf comes up there.
    private func save(_ image: CGImage, scale: Double, source: SourceApp?, region: LastRegion?, displayID: CGDirectDisplayID?) {
        let settings = Settings.shared
        if let region { settings.lastRegion = region }
        if settings.playSound { ShutterSound.play() }
        let saver = CaptureSaver(fileStore: FileStore(folder: settings.saveFolder), captureStore: AppServices.captureStore)
        let format = settings.fileFormat
        let copy = settings.copyToClipboard
        let onShelf = settings.showOnShelf
        let frozen = FrozenImage(image)

        Task {
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    try await saver.save(frozen, scale: scale, format: format, source: source, capturedAt: Date(), onShelf: onShelf)
                }.value
                #if DEBUG
                BenchmarkProbe.fire(.captureSaved(saved.capture.id))
                #endif
                if copy {
                    Self.copyToClipboard(saved)
                    #if DEBUG
                    BenchmarkProbe.fire(.clipboardWritten)
                    #endif
                }
                if onShelf { ShelfController.shared.captureSaved(displayID: displayID) }
                LibraryServices.shared.captureSaved()   // recognise its text
                AutomaticNames.shared.captureSaved(saved.capture.id, displayID: displayID)
                let points = CGSize(width: Double(saved.capture.width) / scale, height: Double(saved.capture.height) / scale)
                CaptureToast.shared.show(.saved(copied: copy, size: points), on: displayID.flatMap(Self.screen))
                Self.log.notice("Saved \(saved.capture.relativePath, privacy: .private) (\(saved.capture.width, privacy: .public)×\(saved.capture.height, privacy: .public) px)")
            } catch let CaptureSaveError.notIndexed(saved, underlying) {
                // The file is there: the capture is not lost. The folder sync adds it to the Library later.
                Self.log.error("Saved capture not indexed: \(underlying.logSummary, privacy: .public)")
                if copy { Self.copyToClipboard(saved) }
                let points = CGSize(width: Double(saved.capture.width) / scale, height: Double(saved.capture.height) / scale)
                CaptureToast.shared.show(.saved(copied: copy, size: points), on: displayID.flatMap(Self.screen))
            } catch let CaptureSaveError.notWritten(png, underlying) {
                // No file: the pixels go to the clipboard whatever the setting, so the capture is not lost.
                Self.log.error("Saving capture failed: \(underlying.logSummary, privacy: .public)")
                Self.copyToClipboard(png: png, fileURL: nil)
                CaptureToast.shared.show(.failed(Self.shortReason(underlying) + " The capture is on the clipboard."),
                                         on: displayID.flatMap(Self.screen))
            } catch {
                Self.log.error("Saving capture failed: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.show(.failed(Self.shortReason(error)), on: displayID.flatMap(Self.screen))
            }
        }
    }

    /// PNG data plus the file URL, so image editors paste pixels and Finder pastes the file.
    private static func copyToClipboard(_ saved: SavedCapture) {
        copyToClipboard(png: saved.pngData, fileURL: saved.fileURL)
    }

    private static func copyToClipboard(png: Data, fileURL: URL?) {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let fileURL { item.setString(fileURL.absoluteString, forType: .fileURL) }
        #if DEBUG
        // A benchmark run copies to a pasteboard of its own (same work), never the user's clipboard.
        let pasteboard = Benchmark.isActive ? NSPasteboard(name: NSPasteboard.Name("pro.kappe.Kappe.benchmark")) : NSPasteboard.general
        #else
        let pasteboard = NSPasteboard.general
        #endif
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    #if DEBUG
    // MARK: Benchmark (Debug/Benchmark.swift)

    /// Esc on the open overlay.
    func benchmarkCancelOverlay() { session?.cancel() }

    /// A drag of `rect` (display-local points, top left) on the first display, released: what mouse-up does.
    func benchmarkCaptureRegion(_ rect: CGRect) {
        guard let session, let display = session.displays.first else { return }
        session.selection = .init(displayID: display.displayID, rect: rect)
        session.captureSelection()
    }
    #endif

    // MARK: Helpers

    /// One line for the error toast.
    private static func shortReason(_ error: Error) -> String { PlainError.message(for: error) }

    private func ensurePermission() -> Bool {
        let permission = ScreenCapturePermission.shared
        permission.refresh()
        guard permission.isGranted else {
            Self.log.notice("Capture: Screen Recording permission missing")
            PermissionWindowController.shared.showForCapture()
            return false
        }
        return true
    }

    private func handle(_ error: Error, context: String) {
        if case CaptureError.permissionDenied = error {
            Self.log.notice("Capture: ScreenCaptureKit reports no permission (\(context, privacy: .public))")
            PermissionWindowController.shared.showForCapture()
        } else {
            Self.log.error("Capture \(context, privacy: .public) failed: \(error.logSummary, privacy: .public)")
            if case CaptureError.displayNotFound = error {
                CaptureToast.shared.problem("Couldn’t take the screenshot", detail: "The display was disconnected.")
            } else if case CaptureError.windowNotFound = error {
                CaptureToast.shared.problem("Couldn’t take the screenshot", detail: "The window was closed.")
            } else {
                CaptureToast.shared.problem("Couldn’t take the screenshot", error)
            }
        }
    }

    private func currentSourceApp() -> SourceApp? {
        var app = NSWorkspace.shared.frontmostApplication
        if app?.processIdentifier == getpid() { app = lastOtherApp }
        guard let app, !app.isTerminated else { return nil }
        return SourceApp(name: app.localizedName, bundleID: app.bundleIdentifier)
    }

    private static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { $0.displayID == id }
    }

    /// The display a countdown shows its number on.
    private static func screen(for target: CaptureTarget) -> NSScreen? {
        switch target {
        case let .region(id, _), let .display(id): return screen(id)
        case let .window(window): return screen(containing: window.frame)
        }
    }

    /// The screen holding the centre of a global (CG, top-left) rect.
    private static func screen(containing rect: CGRect) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.displayID.map { CGDisplayBounds($0).contains(center) } ?? false }
    }

    /// The desktop picture of the screen the window is on, if it is an image file.
    private static func wallpaperURL(for window: ShareableWindow) -> URL? {
        guard let screen = screen(containing: window.frame) ?? NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen),
              !url.hasDirectoryPath else { return nil }
        return url
    }

    nonisolated private static func loadImage(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The menu bar menu fades out after its action fires. The frozen frame must not contain it,
    /// so wait (at most 500 ms) until Kappe has no pop-up menu window on screen.
    /// The menu bar panel sits at the pop-up menu level too, so it is covered by the same check;
    /// a toast from the previous capture is hidden and waited for as well.
    /// From a global shortcut no Kappe menu is open (the panel closes first if it is), so only a
    /// visible toast is waited for and the window-list check is skipped when there is none.
    private func waitForMenusToClose(viaHotkey: Bool = false) async {
        let toast = CaptureToast.shared.windowNumber
        CaptureToast.shared.hide()
        if viaHotkey {
            MenuPanelController.shared.close()
            guard toast != nil else { return }
        }
        let deadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < deadline, Self.hasOpenMenuWindow(orWindow: toast) {
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    private static func hasOpenMenuWindow(orWindow number: Int? = nil) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] else {
            return false
        }
        let pid = getpid()
        let menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.contains {
            guard ($0[kCGWindowOwnerPID] as? pid_t) == pid else { return false }
            return ($0[kCGWindowLayer] as? Int) == menuLayer || (number != nil && ($0[kCGWindowNumber] as? Int) == number)
        }
    }

    static func ms(_ d: Duration) -> Int {
        Int((Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15).rounded())
    }
}

/// The system "Screen Capture" sound, as macOS plays it for ⇧⌘4.
@MainActor
enum ShutterSound {
    private static let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
    private static let sound = NSSound(contentsOfFile: path, byReference: true)

    static func play() {
        guard let sound else {
            CaptureCoordinator.log.error("Shutter sound not found at \(path, privacy: .private)")
            return
        }
        sound.stop()
        sound.play()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
