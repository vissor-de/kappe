// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import os
import KappeCapture
import KappeCore
import KappeTools
import SwiftUI

/// What the overlay hands back to the coordinator.
enum CaptureOutcome {
    case cancelled
    /// Cropped from the frozen frame. `region` is set for region captures (Repeat Last Region).
    case frozen(CGImage, scale: Double, region: LastRegion?, displayID: CGDirectDisplayID)
    /// Needs a fresh capture: windows always, regions and displays when a timer is set.
    case target(CaptureTarget, timer: Int)
    /// Colour or measure mode: a click copied `value`; the toast ("Colour copied", "Measurement copied")
    /// confirms it on that display.
    case copied(title: String, value: String, displayID: CGDirectDisplayID)
    /// Grab text: the frozen frame under the selection, and the selection on screen (AppKit coordinates).
    case grabText(CGImage, selection: CGRect, displayID: CGDirectDisplayID)
    /// Scrolling capture: the selected region (display-local points, top-left origin) to capture live.
    case scrolling(displayID: CGDirectDisplayID, rect: CGRect)
}

enum CaptureTarget {
    case region(displayID: CGDirectDisplayID, rect: CGRect)
    case display(CGDirectDisplayID)
    case window(ShareableWindow)

    var countdownCaption: String {
        switch self {
        case .region: "Capturing the selection in"
        case .display: "Capturing the full screen in"
        case .window: "Capturing the window in"
        }
    }
}

/// One capture overlay: a window per display showing its frozen frame, the mode toolbar on the
/// display under the cursor, and the current mode's selection or highlight.
@MainActor
final class CaptureSession {
    struct Display {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        let image: CGImage
        /// Top-left of the display in global CG coordinates (CGDisplayBounds).
        let origin: CGPoint
        var size: CGSize { screen.frame.size }
    }

    struct Selection: Equatable {
        var displayID: CGDirectDisplayID
        /// Display-local points, top-left origin.
        var rect: CGRect
    }

    /// Grows while the frames arrive: each display's window shows as soon as its own frame is ready.
    private(set) var displays: [Display]
    let source: SourceApp?
    let toolbar: CaptureToolbarModel
    private let onFinish: (CaptureOutcome) -> Void
    private var windows: [CaptureOverlayWindow] = []
    private var toolbarHost: CaptureToolbarHost?
    private var finished = false

    var mode: CaptureMode { toolbar.mode }
    var timer: CaptureTimer { toolbar.timer }

    var selection: Selection? { didSet { if selection != oldValue { redraw() } } }
    /// Window mode: the window under the cursor.
    private(set) var hoveredWindow: ShareableWindow? { didSet { if hoveredWindow != oldValue { redraw() } } }
    /// Full screen mode: the display under the cursor.
    private(set) var hoveredDisplayID: CGDirectDisplayID? { didSet { if hoveredDisplayID != oldValue { redraw() } } }
    /// On-screen windows, front to back. Arrives shortly after the overlay shows.
    var shareableWindows: [ShareableWindow] = [] { didSet { updateHover() } }
    /// Colour picker: recent colours, newest first (Settings.colourHistory).
    private(set) var colourHistory: [RGBColour]
    private var samplers: [CGDirectDisplayID: FrameSampler] = [:]
    /// The overlay view showing the colour picker's loupe (the one under the cursor).
    private weak var loupeOwner: CaptureOverlayView?
    private var cursorHidden = false
    /// UI elements under the pointer (Accessibility), for snapping and measuring.
    let elements = ElementTracker()
    /// ⌘ ⌥ ⇧ ⌃ as last seen. Keys still held from the shortcut that opened the overlay (⇧⌘4) count only
    /// once pressed again, so ⌘ does not start snapping by itself.
    private(set) var modifiers: NSEvent.ModifierFlags = []
    /// Measure: the first element while ⌥ is held (global points).
    private(set) var measureAnchor: CGRect?
    /// Measure: the last dragged distance, shown until the next click or Esc.
    var measureFinished: (displayID: CGDirectDisplayID, guide: MeasureGuide)?

    init(displays: [Display], mode: CaptureMode, timer: CaptureTimer, source: SourceApp?,
         onFinish: @escaping (CaptureOutcome) -> Void) {
        self.displays = displays
        self.source = source
        self.onFinish = onFinish
        toolbar = CaptureToolbarModel(mode: mode)
        toolbar.timer = timer
        toolbar.colourFormat = ColourFormat(rawValue: Settings.shared.colourFormat) ?? .hex
        colourHistory = Settings.shared.colourHistory.compactMap(RGBColour.init(hex:))
        // Weak: the element tracker's background task can call back after the session ended.
        toolbar.onOpenAccessibility = { [weak self] in self?.openAccessibilitySettings() }
        elements.onChange = { [weak self] in self?.redraw() }
        toolbar.onMode = { [weak self] in self?.setMode($0) }
        toolbar.onTimer = { [weak self] in self?.cycleTimer() }
    }

    /// The toolbar's hosting view is made once and given each session's model: making a new SwiftUI host
    /// for every overlay cost about 10 ms of the shortcut-to-overlay time.
    private static var reusableToolbarHost: CaptureToolbarHost?

    private static func toolbarHost(for model: CaptureToolbarModel) -> CaptureToolbarHost {
        if let host = reusableToolbarHost {
            host.rootView = CaptureToolbar(model: model)
            return host
        }
        let host = CaptureToolbarHost(rootView: CaptureToolbar(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        reusableToolbarHost = host
        return host
    }

    /// Launch: the toolbar's host is ready before the first overlay.
    static func prewarmToolbar() {
        _ = toolbarHost(for: CaptureToolbarModel(mode: .region))
    }

    func show() {
        let initial = displays
        displays = []
        if !Benchmark.isActive { NSApp.activate(ignoringOtherApps: true) }   // keys (Esc, Return, arrows) need a key window
        toolbarHost = Self.toolbarHost(for: toolbar)
        initial.forEach(add)
        updateHints()
        trackPointer()
    }

    /// Another display's frame arrived after the overlay showed: its window joins the session.
    func add(_ display: Display) {
        guard !finished, self.display(display.displayID) == nil else { return }
        displays.append(display)
        let sampler = sampler(for: display)
        Task.detached(priority: .userInitiated) { sampler.preload() }
        let window = OverlayWindowPool.shared.window(for: display, session: self)
        windows.append(window)
        // The toolbar and the key window go to the display under the cursor, or to the first one shown
        // until that display's frame arrives.
        let underMouse = windowUnderMouse() === window || windows.count == 1
        updateHover()
        if underMouse { placeToolbar() }
        window.overlayView.refresh()
        orderIn(window)
        if underMouse { focusWindowUnderMouse() }
        CATransaction.flush()   // on screen now, not at the end of this turn (and the benchmark's time includes it)
    }

    /// The toolbar sits on the display under the cursor (or the first one shown until that one arrives).
    private func placeToolbar() {
        guard let host = toolbarHost, let target = windowUnderMouse() ?? windows.first else { return }
        if host.superview !== target.overlayView { target.overlayView.adoptToolbar(host) }
    }

    private func orderIn(_ window: CaptureOverlayWindow) {
        Benchmark.conceal(window)
        window.orderFrontRegardless()
        window.displayIfNeeded()
    }

    private func focusWindowUnderMouse() {
        let mouseWindow = windowUnderMouse() ?? windows.first
        if !Benchmark.isActive { mouseWindow?.makeKey() }
        mouseWindow?.overlayView.updateCursorAtMouse()
        updateCursorVisibility()
        // The colour picker's loupe reads the frozen frame's pixels: it follows on the next turn, so the
        // frame is on screen first.
        Task { @MainActor [weak self, weak mouseWindow] in
            guard let self, !self.finished else { return }
            mouseWindow?.overlayView.updateLoupeAtMouse()
        }
    }

    // MARK: Mode, timer

    func setMode(_ mode: CaptureMode) {
        guard mode != toolbar.mode else { return }
        toolbar.mode = mode
        updateHover()
        toolbarHost.flatMap { $0.superview as? CaptureOverlayView }?.layoutToolbar()
        measureAnchor = nil
        measureFinished = nil
        redraw()
        updateCursorVisibility()
        windowUnderMouse()?.overlayView.updateLoupeAtMouse()
        updateHints()
        trackPointer()
    }

    // MARK: Elements (snap and measure)

    static let trackedModifiers: NSEvent.ModifierFlags = [.command, .option, .shift, .control]

    /// Capture-element.png: in region mode (and Grab text), holding ⌘ snaps to the UI element under the pointer.
    var snapping: Bool { mode.selectsRegion && modifiers.contains(.command) }

    /// Whether the scroll wheel and [ ] move through the element levels.
    var levelsActive: Bool { (snapping && selection == nil) || mode == .measure }

    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        let next = flags.intersection(Self.trackedModifiers)
        guard next != modifiers else { return }
        let old = modifiers
        modifiers = next
        if mode == .measure, next.contains(.option) != old.contains(.option) {
            measureAnchor = next.contains(.option) ? elements.current?.frame : nil
        }
        updateHints()
        trackPointer()
        redraw()
        windowUnderMouse()?.overlayView.updateLoupeAtMouse()
    }

    /// Looks up the elements under the pointer while a feature uses them (and Accessibility is on).
    func trackPointer() {
        guard snapping || mode == .measure, ElementLocator.isTrusted else {
            elements.clear()
            return
        }
        let p = NSEvent.mouseLocation
        guard let (display, local) = locate(p) else { return }
        elements.request(CGPoint(x: display.origin.x + local.x, y: display.origin.y + local.y))
    }

    /// The hint bar for ⌘ in region mode, and the Accessibility hint while a feature needs it and it is off.
    /// The system prompt is shown once ever, the first time a feature needs the permission.
    private func updateHints() {
        let elementHint = snapping
        let needsAccess = snapping || mode == .measure
        var hint: String?
        if needsAccess, !ElementLocator.isTrusted {
            if !Settings.shared.accessibilityRequested {
                Settings.shared.accessibilityRequested = true
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            hint = mode == .measure ? "Measuring elements needs Accessibility for Kappe."
                : "Snapping to elements needs Accessibility for Kappe."
        }
        guard toolbar.elementHint != elementHint || toolbar.accessibilityHint != hint else { return }
        toolbar.elementHint = elementHint
        toolbar.accessibilityHint = hint
        toolbarHost.flatMap { $0.superview as? CaptureOverlayView }?.layoutToolbar()
    }

    /// The hint's button: Privacy & Security › Accessibility, with the overlay closed.
    private func openAccessibilitySettings() {
        cancel()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Measure: a click copies the value shown.
    func copyMeasurement(_ value: String, displayID: CGDirectDisplayID) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        end(.copied(title: "Measurement copied", value: value, displayID: displayID))
    }

    /// Esc: in measure mode a shown distance goes first, then the overlay.
    func escape() {
        if mode == .measure, measureFinished != nil {
            measureFinished = nil
            redraw()
            return
        }
        cancel()
    }

    /// Colour mode hides the pointer: the loupe's centre pixel is the pointer.
    private func updateCursorVisibility() {
        let hide = mode == .colour
        guard hide != cursorHidden, !Benchmark.isActive else { return }
        cursorHidden = hide
        if hide { NSCursor.hide() } else { NSCursor.unhide() }
    }

    // MARK: Colour picker

    func sampler(for display: Display) -> FrameSampler {
        if let s = samplers[display.displayID] { return s }
        let s = FrameSampler(image: display.image)
        samplers[display.displayID] = s
        return s
    }

    /// The view now showing the loupe; the one that showed it before hides its own.
    func claimLoupe(_ view: CaptureOverlayView) {
        if loupeOwner !== view { loupeOwner?.hideLoupes() }
        loupeOwner = view
    }

    /// Space in colour mode: the next format, kept as the default.
    func cycleColourFormat() {
        toolbar.colourFormat = toolbar.colourFormat.next
        Settings.shared.colourFormat = toolbar.colourFormat.rawValue
        toolbarHost.flatMap { $0.superview as? CaptureOverlayView }?.layoutToolbar()
    }

    /// Click (or Return) in colour mode: copies the colour under `local` in the chosen format and adds it
    /// to Recent. With Shift the picker stays open for the next colour.
    func pickColour(on display: Display, at local: CGPoint, keepOpen: Bool) {
        let imageSize = CGSize(width: display.image.width, height: display.image.height)
        guard let pixel = PixelSampler.pixel(at: local, displaySize: display.size, imageSize: imageSize),
              let colour = sampler(for: display).colour(at: pixel) else { return }
        let text = colour.formatted(toolbar.colourFormat)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        colourHistory = ColourHistory.adding(colour, to: colourHistory)
        Settings.shared.colourHistory = colourHistory.map(\.hex)
        if keepOpen {
            loupeOwner?.updateLoupeAtMouse()
        } else {
            end(.copied(title: "Colour copied", value: text, displayID: display.displayID))
        }
    }

    /// Arrow keys before a region is drawn, and in colour mode: the pointer moves by `delta` points
    /// on its display.
    func moveCursor(by delta: CGVector) {
        guard let (display, local) = locate(NSEvent.mouseLocation),
              let view = windows.first(where: { $0.overlayView.display?.displayID == display.displayID })?.overlayView else { return }
        let target = CGPoint(x: min(max(0, local.x + delta.dx), display.size.width - 1),
                             y: min(max(0, local.y + delta.dy), display.size.height - 1))
        CGWarpMouseCursorPosition(CGPoint(x: display.origin.x + target.x, y: display.origin.y + target.y))
        CGAssociateMouseAndMouseCursorPosition(1)   // no pause in mouse events after the warp
        view.updateLoupe(at: target)
    }

    /// Whether arrow keys move the pointer (true) or nudge the selection.
    var arrowsMoveCursor: Bool {
        switch mode {
        case .colour, .measure: true
        case .region, .scrolling, .text: selection == nil && !snapping
        case .window, .fullScreen: false
        }
    }

    func cycleTimer() {
        toolbar.timer = toolbar.timer.next
        toolbarHost.flatMap { $0.superview as? CaptureOverlayView }?.layoutToolbar()
    }

    /// Space bar in window mode.
    func cycleWindowBackground() {
        Settings.shared.windowBackground = Settings.shared.windowBackground.next
    }

    // MARK: Pointer

    func mouseMoved(on view: CaptureOverlayView) {
        if toolbarHost?.superview !== view, let host = toolbarHost { view.adoptToolbar(host) }
        updateHover()
        trackPointer()
    }

    func updateHover() {
        guard let (display, local) = locate(NSEvent.mouseLocation) else { return }
        switch mode {
        case .window:
            let global = CGPoint(x: local.x + display.origin.x, y: local.y + display.origin.y)
            hoveredWindow = shareableWindows.first { $0.frame.contains(global) }
            hoveredDisplayID = nil
        case .fullScreen:
            hoveredDisplayID = display.displayID
            hoveredWindow = nil
        case .region, .scrolling, .colour, .measure, .text:
            hoveredWindow = nil
            hoveredDisplayID = nil
        }
    }

    /// The display under an AppKit screen point and that point in display-local, top-left points.
    private func locate(_ point: NSPoint) -> (Display, CGPoint)? {
        guard let display = displays.first(where: { NSMouseInRect(point, $0.screen.frame, false) }) else { return nil }
        let f = display.screen.frame
        return (display, CGPoint(x: point.x - f.minX, y: f.maxY - point.y))
    }

    fileprivate func windowUnderMouse() -> CaptureOverlayWindow? {
        windows.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
    }

    func redraw() { windows.forEach { $0.overlayView.refresh() } }

    // MARK: Capturing

    /// Arrow keys: moves the selection by `delta` points, staying on its display.
    func nudge(by delta: CGVector) {
        guard mode.selectsRegion, let s = selection, let display = display(s.displayID) else { return }
        let bounds = CGRect(origin: .zero, size: display.size)
        selection = Selection(displayID: s.displayID, rect: SelectionGeometry.move(s.rect, by: delta, in: bounds))
    }

    /// Return: captures what the current mode points at.
    func captureCurrent() {
        switch mode {
        case .region: captureSelection()
        case .scrolling: startScrolling()
        case .text: grabText()
        case .fullScreen:
            if let id = hoveredDisplayID ?? locate(NSEvent.mouseLocation)?.0.displayID { captureDisplay(id) }
        case .window:
            if let hoveredWindow { captureWindow(hoveredWindow) }
        case .colour:
            if let (display, local) = locate(NSEvent.mouseLocation) { pickColour(on: display, at: local, keepOpen: false) }
        case .measure:
            if let view = windowUnderMouse()?.overlayView, let value = view.measureValue {
                copyMeasurement(value, displayID: view.display.displayID)
            }
        }
    }

    func captureSelection() {
        guard let selection, let display = display(selection.displayID) else { return }
        if timer != .off {
            end(.target(.region(displayID: selection.displayID, rect: selection.rect), timer: timer.seconds))
            return
        }
        let imageSize = CGSize(width: display.image.width, height: display.image.height)
        guard let pixels = SelectionGeometry.pixelRect(for: selection.rect, displaySize: display.size, imageSize: imageSize),
              let cropped = display.image.cropping(to: pixels) else {
            CaptureCoordinator.log.error("Region capture: empty crop for \(String(describing: selection.rect), privacy: .public)")
            return
        }
        let scale = SelectionGeometry.scale(displaySize: display.size, imageSize: imageSize)
        end(.frozen(cropped, scale: scale, region: RepeatRegion.lastRegion(displayID: selection.displayID, rect: selection.rect),
                    displayID: selection.displayID))
    }

    /// Scrolling: the overlay closes and the selected region is captured live (ScrollingCapture).
    /// The self-timer does not apply.
    func startScrolling() {
        guard let selection, selection.rect.width >= 1, selection.rect.height >= 1 else { return }
        end(.scrolling(displayID: selection.displayID, rect: selection.rect))
    }

    /// Grab text: the overlay closes at once with the crop; recognition runs after (CaptureCoordinator).
    func grabText() {
        guard let selection, let display = display(selection.displayID),
              let crop = TextGrab.crop(display.image, selection: selection.rect, displaySize: display.size) else { return }
        let f = display.screen.frame
        let onScreen = CGRect(x: f.minX + selection.rect.minX, y: f.maxY - selection.rect.maxY,
                              width: selection.rect.width, height: selection.rect.height)
        end(.grabText(crop, selection: onScreen, displayID: selection.displayID))
    }

    func captureDisplay(_ id: CGDirectDisplayID) {
        guard let display = display(id) else { return }
        if timer != .off {
            end(.target(.display(id), timer: timer.seconds))
            return
        }
        let scale = SelectionGeometry.scale(displaySize: display.size,
                                            imageSize: CGSize(width: display.image.width, height: display.image.height))
        end(.frozen(display.image, scale: scale, region: nil, displayID: id))
    }

    func captureWindow(_ window: ShareableWindow) {
        end(.target(.window(window), timer: timer.seconds))
    }

    /// Key R: the last region at once, or stay in region mode if it can not be used.
    func repeatLastRegion() {
        let sizes = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, $0.size) })
        switch RepeatRegion.plan(for: Settings.shared.lastRegion, displays: sizes) {
        case let .capture(displayID, rect):
            setMode(.region)
            selection = Selection(displayID: displayID, rect: rect)
            captureSelection()
        case .selectRegion:
            setMode(.region)
        }
    }

    func display(_ id: CGDirectDisplayID) -> Display? { displays.first { $0.displayID == id } }

    // MARK: Ending

    func cancel() { end(.cancelled) }

    private func end(_ outcome: CaptureOutcome) {
        guard !finished else { return }
        finished = true
        // The windows go back to the pool, hidden, without their frozen frames.
        windows.forEach { OverlayWindowPool.shared.recycle($0) }
        windows.removeAll()
        // The reused toolbar host lets go of this session (its model's actions point at it).
        toolbarHost?.removeFromSuperview()
        toolbarHost?.rootView = CaptureToolbar(model: CaptureToolbarModel(mode: .region))
        toolbarHost = nil
        elements.clear()
        elements.onChange = {}
        if cursorHidden {
            cursorHidden = false
            NSCursor.unhide()
        }
        NSCursor.arrow.set()
        // Hand focus back to the app the user was in.
        if let bundleID = source?.bundleID,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
        }
        onFinish(outcome)
    }
}

// MARK: - Window

/// Overlay windows made ahead of time, one per display, kept hidden between captures: making a window,
/// its views and layers for every display cost most of the shortcut-to-overlay time. Rebuilt when the
/// displays change. A hidden window holds no frozen frame. Windows are made deferred (no window-server
/// surfaces until first shown, about 50 MB for three displays); a minute after the last capture they are
/// swapped for fresh deferred ones, so idle memory stays small while captures in a row reuse them.
@MainActor
final class OverlayWindowPool {
    static let shared = OverlayWindowPool()
    private var windows: [CGDirectDisplayID: CaptureOverlayWindow] = [:]
    private var observer: NSObjectProtocol?
    private var trimTask: Task<Void, Never>?
    static let trimDelay: Duration = .seconds(60)

    private init() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OverlayWindowPool.shared.prepare() }
        }
    }

    /// Launch and display changes: a hidden window for every display, none for displays that are gone.
    func prepare() {
        let screens = NSScreen.screens.compactMap { screen in screen.displayID.map { (screen, $0) } }
        let ids = Set(screens.map(\.1))
        for (id, window) in windows where !ids.contains(id) && !window.overlayView.isAttached {
            window.close()
            windows[id] = nil
        }
        for (screen, id) in screens where windows[id] == nil {
            windows[id] = CaptureOverlayWindow(screen: screen)
        }
    }

    /// The display's window, holding this session's frame; made now if the display is new.
    func window(for display: CaptureSession.Display, session: CaptureSession) -> CaptureOverlayWindow {
        let window: CaptureOverlayWindow
        if let pooled = windows[display.displayID], !pooled.overlayView.isAttached {
            window = pooled
        } else {
            window = CaptureOverlayWindow(screen: display.screen)
            windows[display.displayID] = window
        }
        window.attach(display, session: session)
        return window
    }

    /// While the frames are being taken: the hidden windows go on screen fully transparent and
    /// click-through, so the window server's work of putting them on screen (20–25 ms) overlaps the
    /// capture instead of following it. A transparent window adds nothing to the captured frames.
    /// The frames leave out every Kappe window anyway (DisplayCapturer); a staged window is also emptied
    /// first, so nothing from the last capture (its frame, loupe, toolbar) is in it when it goes on screen.
    func stage() {
        trimTask?.cancel()
        for window in windows.values where !window.overlayView.isAttached {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.overlayView.detach()
            window.displayIfNeeded()
            window.orderFrontRegardless()
        }
    }

    /// Staged windows that no session took (a frame failed, or the overlay closed meanwhile).
    func unstage() {
        for window in windows.values where !window.overlayView.isAttached && window.isVisible {
            window.orderOut(nil)
        }
    }

    func recycle(_ window: CaptureOverlayWindow) {
        // Transparent and empty before it leaves the screen, so it never comes back showing the last capture.
        window.alphaValue = 0
        window.orderOut(nil)
        window.overlayView.detach()
        window.displayIfNeeded()
        trimTask?.cancel()
        trimTask = Task { [weak self] in
            try? await Task.sleep(for: Self.trimDelay)
            guard !Task.isCancelled else { return }
            self?.trim()
        }
    }

    /// Swaps every idle window for a fresh deferred one, letting go of its window-server surfaces.
    func trim() {
        for (id, window) in windows where !window.overlayView.isAttached && !window.isVisible {
            let screen = window.screen ?? NSScreen.screens.first { $0.displayID == id }
            window.close()
            windows[id] = screen.map(CaptureOverlayWindow.init(screen:))
        }
    }
}

/// The capture toolbar's hosting view, reused by every session. Its frame follows its content: SwiftUI
/// reports a new size (mode or timer change, a hint appearing) after its own update pass, and the host is
/// placed again then. Sizing it from `fittingSize` right after a change used to read the previous size, so
/// the bar was cut off at both ends (the Region label first).
final class CaptureToolbarHost: NSHostingView<CaptureToolbar> {
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        // After SwiftUI's update pass, never inside it.
        Task { @MainActor [weak self] in
            guard let self, let overlay = self.superview as? CaptureOverlayView else { return }
            if overlay.isAttached, self.frame.size != self.contentSize { overlay.layoutToolbar() }
        }
    }

    /// The content's own size, never smaller than what SwiftUI asks for.
    var contentSize: CGSize {
        let intrinsic = intrinsicContentSize
        let fitting = fittingSize
        let width = intrinsic.width == NSView.noIntrinsicMetric ? fitting.width : max(intrinsic.width, fitting.width)
        let height = intrinsic.height == NSView.noIntrinsicMetric ? fitting.height : max(intrinsic.height, fitting.height)
        return CGSize(width: ceil(width), height: ceil(height))
    }
}

final class CaptureOverlayWindow: NSWindow {
    let overlayView: CaptureOverlayView

    init(screen: NSScreen) {
        overlayView = CaptureOverlayView(size: screen.frame.size)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: true)
        setFrame(screen.frame, display: false)
        level = .screenSaver                       // above the menu bar and the Dock
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        contentView = overlayView
        makeFirstResponder(overlayView)
    }

    func attach(_ display: CaptureSession.Display, session: CaptureSession) {
        if frame != display.screen.frame { setFrame(display.screen.frame, display: false) }
        alphaValue = 1
        ignoresMouseEvents = false
        overlayView.attach(display, session: session)
        makeFirstResponder(overlayView)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - View

/// Frozen frame (an image layer) under the chrome, plus all mouse and keyboard handling.
final class CaptureOverlayView: NSView {
    private enum Drag {
        case create(anchor: CGPoint)
        case move(start: CGPoint, original: CGRect)
        case resize(SelectionHandle, original: CGRect)
    }

    /// Set while a session shows this view (the pool keeps it, detached, between captures).
    private(set) var display: CaptureSession.Display!
    private weak var session: CaptureSession!
    private let chrome: CaptureChromeView
    private let loupe = ColourLoupeView()
    private let colourPanel = ColourPanelView()
    private let measureView = MeasureView()
    private var drag: Drag?
    /// Region mode: the element shown under the pointer (⌘ held); a click without a drag captures it.
    private var highlightedElement: CGRect?
    private var elementClick: CGRect?
    private var scrollAmount: CGFloat = 0
    /// Measure: the distance being dragged (display-local points on the pixel grid).
    private var measureDrag: (start: CGPoint, end: CGPoint, moved: Bool)?
    private var finishedBeforeClick: MeasureGuide?
    private var boxCache: (pixel: PixelPoint, guides: [MeasureGuide], value: String?)?
    private var lastDragPoint: CGPoint = .zero
    /// The toolbar, only while it sits on this display.
    private var toolbarHost: CaptureToolbarHost? { subviews.lazy.compactMap { $0 as? CaptureToolbarHost }.first }

    init(size: CGSize) {
        let frame = CGRect(origin: .zero, size: size)
        chrome = CaptureChromeView(frame: frame)
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        chrome.autoresizingMask = [.width, .height]
        addSubview(chrome)
        measureView.frame = frame
        measureView.autoresizingMask = [.width, .height]
        addSubview(measureView)
        for view in [loupe, colourPanel] as [NSView] {
            view.isHidden = true
            addSubview(view)
        }
        loupe.frame.size = CGSize(width: MagnifierLayout.colour.outerSize, height: MagnifierLayout.colour.outerSize)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isAttached: Bool { display != nil && session != nil }

    /// True when input or a call reaches this view after its capture ended. The pool keeps the view, and
    /// AppKit still sends the rest of a click (mouse-up, drags) to the view that got the mouse-down, even when
    /// that mouse-down took the capture and ended the session (window and full screen modes, a double-click,
    /// ⌘-click on an element). `display` and `session` are nil then; the input is ignored and logged.
    private func ignoredWhileDetached(_ what: StaticString) -> Bool {
        guard !isAttached else { return false }
        CaptureOverlayView.log.info("Overlay \(String(describing: what), privacy: .public) after its capture ended; ignored")
        return true
    }
    private static let log = Logger(subsystem: "pro.kappe.Kappe", category: "capture")

    /// A new capture: this display's frozen frame, and nothing left over from the last capture.
    func attach(_ display: CaptureSession.Display, session: CaptureSession) {
        self.display = display
        self.session = session
        if frame.size != display.size { setFrameSize(display.size) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = display.image
        layer?.contentsScale = display.screen.backingScaleFactor
        CATransaction.commit()
        drag = nil
        highlightedElement = nil
        elementClick = nil
        scrollAmount = 0
        measureDrag = nil
        finishedBeforeClick = nil
        boxCache = nil
        lastDragPoint = .zero
        measureView.scene = .empty
        hideLoupes()
    }

    /// Hidden in the pool: the frozen frame is let go.
    func detach() {
        if toolbarHost?.superview === self { toolbarHost?.removeFromSuperview() }   // the shared host may be elsewhere now
        layer?.contents = nil
        measureView.scene = .empty
        hideLoupes()
        display = nil
        session = nil
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var localBounds: CGRect { CGRect(origin: .zero, size: bounds.size) }

    private var localSelection: CGRect? {
        guard session.mode.selectsRegion, let s = session.selection, s.displayID == display.displayID else { return nil }
        return s.rect
    }

    // MARK: Toolbar

    func adoptToolbar(_ host: NSView) {
        if ignoredWhileDetached("adoptToolbar") { return }
        host.removeFromSuperview()
        addSubview(host)
        layoutToolbar()
    }

    /// Centred, 40 pt above the bottom edge.
    func layoutToolbar() {
        if ignoredWhileDetached("layoutToolbar") { return }
        guard let host = toolbarHost else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.contentSize
        host.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(),
                            y: bounds.height - CaptureStyle.toolbarBottom - size.height,
                            width: size.width, height: size.height)
    }

    // MARK: Chrome

    func refresh() {
        if ignoredWhileDetached("refresh") { return }
        switch session.mode {
        case .region, .scrolling:
            highlightedElement = elementUnderPointer()
            if let rect = highlightedElement, let level = session.elements.current {
                chrome.content = .element(rect, label: level.label, size: SelectionGeometry.sizeLabel(for: level.frame))
            } else {
                chrome.content = .region(localSelection)
            }
        case .text:
            highlightedElement = elementUnderPointer()
            if let rect = highlightedElement, let level = session.elements.current {
                chrome.content = .element(rect, label: level.label, size: SelectionGeometry.sizeLabel(for: level.frame))
            } else {
                chrome.content = .text(localSelection)
            }
        case .colour, .measure:
            highlightedElement = nil
            chrome.content = .none
        case .fullScreen:
            chrome.content = .display(highlighted: session.hoveredDisplayID == display.displayID)
        case .window:
            if let w = session.hoveredWindow {
                let local = w.frame.offsetBy(dx: -display.origin.x, dy: -display.origin.y)
                chrome.content = .window(local, app: w.appName, detail: Self.windowDetail(w))
            } else {
                chrome.content = .window(nil, app: nil, detail: "")
            }
        }
        if !session.mode.selectsRegion { highlightedElement = nil }
        updateMeasureAtMouse()
        if toolbarHost != nil { layoutToolbar() }
    }

    /// The current element in this display's points, while ⌘ is held in region mode before a selection,
    /// on the display under the pointer.
    private func elementUnderPointer() -> CGRect? {
        guard session.snapping, session.selection == nil, drag == nil, let level = session.elements.current,
              let window, NSMouseInRect(NSEvent.mouseLocation, window.frame, false) else { return nil }
        let rect = level.frame.offsetBy(dx: -display.origin.x, dy: -display.origin.y).intersection(localBounds)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
        return rect
    }

    /// Element frames in this display's points, for edge snapping.
    private var localElementFrames: [CGRect] {
        session.elements.levels.map { $0.frame.offsetBy(dx: -display.origin.x, dy: -display.origin.y) }
    }

    /// "Checkout, 1080 × 700": the window title (if any) and its size in points.
    static func windowDetail(_ w: ShareableWindow) -> String {
        let size = SelectionGeometry.sizeLabel(for: w.frame)
        if let title = w.title, !title.isEmpty { return "\(title), \(size)" }
        return size
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if ignoredWhileDetached("mouseDown") { return }
        window?.makeKey()
        let p = convert(event.locationInWindow, from: nil)
        switch session.mode {
        case .fullScreen:
            session.captureDisplay(display.displayID)
        case .window:
            session.updateHover()
            if let w = session.hoveredWindow { session.captureWindow(w) }
        case .region, .scrolling, .text:
            elementClick = highlightedElement
            regionMouseDown(at: p, clickCount: event.clickCount)
        case .measure:
            measureMouseDown(at: p)
        case .colour:
            session.pickColour(on: display, at: p, keepOpen: event.modifierFlags.contains(.shift))
        }
    }

    private func regionMouseDown(at p: CGPoint, clickCount: Int) {
        lastDragPoint = p
        if let rect = localSelection {
            if clickCount == 2, rect.contains(p) {
                session.captureCurrent()
                return
            }
            if let handle = handle(at: p, in: rect) {
                drag = .resize(handle, original: rect)
                return
            }
            if rect.contains(p) {
                drag = .move(start: p, original: rect)
                NSCursor.closedHand.set()
                return
            }
        }
        let anchor = SelectionGeometry.clamp(p, to: localBounds)
        drag = .create(anchor: anchor)
        session.selection = CaptureSession.Selection(displayID: display.displayID, rect: CGRect(origin: anchor, size: .zero))
    }

    override func mouseDragged(with event: NSEvent) {
        if ignoredWhileDetached("mouseDragged") { return }
        if session.mode == .measure {
            measureMouseDragged(to: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
            return
        }
        guard session.mode.selectsRegion else { return }
        session.trackPointer()
        lastDragPoint = convert(event.locationInWindow, from: nil)
        updateDrag(modifiers: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        if ignoredWhileDetached("mouseUp") { return }
        if session.mode == .measure {
            measureMouseUp(at: convert(event.locationInWindow, from: nil))
            return
        }
        if case .create = drag, let rect = localSelection, rect.width < 1 || rect.height < 1 {
            if let element = elementClick {
                // ⌘-click on a highlighted element captures exactly its frame.
                drag = nil
                elementClick = nil
                session.selection = CaptureSession.Selection(displayID: display.displayID, rect: element)
                session.captureCurrent()
                return
            }
            session.selection = nil   // a click without a drag clears the selection
        }
        if session.mode == .text || session.mode == .scrolling, case .create = drag, localSelection != nil {
            // Grab text: release reads the text at once (Tool-text.png has no adjusting step).
            // Scrolling: release goes straight to the scrolling state (Scrolling.png).
            drag = nil
            elementClick = nil
            session.captureCurrent()
            return
        }
        elementClick = nil
        drag = nil
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func flagsChanged(with event: NSEvent) {
        if ignoredWhileDetached("flagsChanged") { return }
        session.modifiersChanged(event.modifierFlags)
        if drag != nil { updateDrag(modifiers: event.modifierFlags) }
        if let d = measureDrag {
            measureMouseDragged(to: d.end, shift: event.modifierFlags.contains(.shift), raw: lastMeasurePoint)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if ignoredWhileDetached("scrollWheel") { return }
        guard session.levelsActive else { return }
        scrollAmount += event.scrollingDeltaY
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 12 : 1
        guard abs(scrollAmount) >= threshold else { return }
        session.elements.step(scrollAmount > 0 ? 1 : -1)   // up: the next larger element
        scrollAmount = 0
    }

    // MARK: Measure

    private var lastMeasurePoint: CGPoint = .zero
    private var pixelScale: CGFloat { CGFloat(display.image.width) / max(1, bounds.width) }

    /// What a click or Return copies now.
    var measureValue: String? { measureView.scene.copyValue }

    private func measureMouseDown(at p: CGPoint) {
        if let f = session.measureFinished, f.displayID == display.displayID { finishedBeforeClick = f.guide }
        session.measureFinished = nil
        let start = MeasureMath.onPixelGrid(SelectionGeometry.clamp(p, to: localBounds), scale: pixelScale)
        lastMeasurePoint = p
        measureDrag = (start, start, false)
        session.redraw()
    }

    private func measureMouseDragged(to p: CGPoint, shift: Bool, raw: CGPoint? = nil) {
        guard var d = measureDrag else { return }
        let point = raw ?? p
        lastMeasurePoint = point
        var end = MeasureMath.onPixelGrid(SelectionGeometry.clamp(point, to: localBounds), scale: pixelScale)
        if shift { end = MeasureMath.axisLocked(from: d.start, to: end) }
        d.end = end
        if hypot(end.x - d.start.x, end.y - d.start.y) >= 2 { d.moved = true }
        measureDrag = d
        updateMeasureAtMouse()
    }

    private func measureMouseUp(at p: CGPoint) {
        defer { finishedBeforeClick = nil }
        guard let d = measureDrag else { return }
        measureDrag = nil
        if d.moved {
            session.measureFinished = (display.displayID, MeasureGuide(start: d.start, end: d.end))
            updateMeasureAtMouse()
            return
        }
        // A click: the distance just shown, else what the pointer measures.
        updateMeasure(at: p)
        if let value = finishedBeforeClick?.copyValue ?? measureView.scene.copyValue {
            session.copyMeasurement(value, displayID: display.displayID)
        }
    }

    func updateMeasureAtMouse() {
        if ignoredWhileDetached("updateMeasureAtMouse") { return }
        guard session.mode == .measure, let window else {
            measureView.scene = .empty
            return
        }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        updateMeasure(at: bounds.contains(p) ? p : nil)
    }

    /// Tool-measure.png: a dragged distance; else the element under the pointer with its size and the
    /// distances from its sides to the next edges in the frame; with ⌥, the spacing between the first
    /// element and the one under the pointer. Without element data, the distances from the pointer to the
    /// edges around it.
    private func updateMeasure(at point: CGPoint?) {
        guard session.mode == .measure else {
            measureView.scene = .empty
            return
        }
        if let d = measureDrag, d.moved {
            let guide = MeasureGuide(start: d.start, end: d.end)
            measureView.scene = MeasureScene(guides: [guide], copyValue: guide.copyValue)
            return
        }
        if let f = session.measureFinished {
            measureView.scene = f.displayID == display.displayID
                ? MeasureScene(guides: [f.guide], copyValue: f.guide.copyValue) : .empty
            return
        }
        guard let point else {
            measureView.scene = .empty
            return
        }
        let p = SelectionGeometry.clamp(point, to: localBounds)
        let toLocal = { (r: CGRect) in r.offsetBy(dx: -self.display.origin.x, dy: -self.display.origin.y) }
        let anchor = session.measureAnchor.map(toLocal)
        let element = session.elements.current.map { toLocal($0.frame) }.flatMap { r -> CGRect? in
            r.insetBy(dx: -1, dy: -1).contains(p) ? r : nil
        }
        if let anchor, let element, anchor != element {
            let spacing = MeasureMath.spacing(between: anchor, and: element)
            var skip = Set<EdgeScanner.Direction>()
            if element.minX >= anchor.maxX { skip.insert(.right) }
            if element.maxX <= anchor.minX { skip.insert(.left) }
            if element.minY >= anchor.maxY { skip.insert(.down) }
            if element.maxY <= anchor.minY { skip.insert(.up) }
            if anchor.contains(element) || element.contains(anchor) { skip = Set(EdgeScanner.Direction.allCases) }
            let edges = edgeGuides(for: anchor).filter { !skip.contains($0.direction) }.map(\.guide)
            measureView.scene = MeasureScene(solid: anchor, dashed: element, guides: spacing + edges,
                                             sizeLabel: MeasureMath.size(anchor.size),
                                             copyValue: MeasureMath.copyValue(spacing) ?? MeasureMath.size(anchor.size))
        } else if let rect = anchor ?? element {
            measureView.scene = MeasureScene(solid: rect, guides: edgeGuides(for: rect).map(\.guide),
                                             sizeLabel: MeasureMath.size(rect.size), copyValue: MeasureMath.size(rect.size))
        } else {
            let box = boxGuides(at: p)
            measureView.scene = MeasureScene(guides: box.guides, copyValue: box.value)
        }
    }

    /// From the middle of each side of `rect` outward to the first colour change in the frozen frame.
    private func edgeGuides(for rect: CGRect) -> [(direction: EdgeScanner.Direction, guide: MeasureGuide)] {
        let s = pixelScale
        let sampler = session.sampler(for: display)
        var result: [(EdgeScanner.Direction, MeasureGuide)] = []
        for direction in EdgeScanner.Direction.allCases {
            let start: PixelPoint
            switch direction {
            case .up: start = PixelPoint(x: Int(rect.midX * s), y: Int((rect.minY * s).rounded()) - 1)
            case .down: start = PixelPoint(x: Int(rect.midX * s), y: Int((rect.maxY * s).rounded()))
            case .left: start = PixelPoint(x: Int((rect.minX * s).rounded()) - 1, y: Int(rect.midY * s))
            case .right: start = PixelPoint(x: Int((rect.maxX * s).rounded()), y: Int(rect.midY * s))
            }
            guard let run = EdgeScanner.run(in: sampler, from: start, direction) else { continue }
            let d = CGFloat(run) / s
            let guide: MeasureGuide = switch direction {
            case .up: MeasureGuide(start: CGPoint(x: rect.midX, y: rect.minY - d), end: CGPoint(x: rect.midX, y: rect.minY))
            case .down: MeasureGuide(start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.maxY + d))
            case .left: MeasureGuide(start: CGPoint(x: rect.minX - d, y: rect.midY), end: CGPoint(x: rect.minX, y: rect.midY))
            case .right: MeasureGuide(start: CGPoint(x: rect.maxX, y: rect.midY), end: CGPoint(x: rect.maxX + d, y: rect.midY))
            }
            result.append((direction, guide))
        }
        return result
    }

    /// No element: the same-coloured span around the pointer, across and down.
    private func boxGuides(at p: CGPoint) -> (guides: [MeasureGuide], value: String?) {
        let s = pixelScale
        guard let pixel = PixelSampler.pixel(at: p, displaySize: bounds.size,
                                             imageSize: CGSize(width: display.image.width, height: display.image.height)) else {
            return ([], nil)
        }
        if let cache = boxCache, cache.pixel == pixel { return (cache.guides, cache.value) }
        let box = EdgeScanner.box(in: session.sampler(for: display), around: pixel)
        let cx = CGFloat(pixel.x) / s, cy = CGFloat(pixel.y) / s
        var guides: [MeasureGuide] = []
        let minX = box.minX.map { CGFloat($0) / s }, maxX = box.maxX.map { CGFloat($0) / s }
        let minY = box.minY.map { CGFloat($0) / s }, maxY = box.maxY.map { CGFloat($0) / s }
        if minX != nil || maxX != nil {
            guides.append(MeasureGuide(start: CGPoint(x: minX ?? cx, y: cy), end: CGPoint(x: maxX ?? cx, y: cy)))
        }
        if minY != nil || maxY != nil {
            guides.append(MeasureGuide(start: CGPoint(x: cx, y: minY ?? cy), end: CGPoint(x: cx, y: maxY ?? cy)))
        }
        guides = guides.filter { $0.dx > 0 || $0.dy > 0 }
        let value = MeasureMath.copyValue(guides)
        boxCache = (pixel, guides, value)
        return (guides, value)
    }

    private func updateDrag(modifiers: NSEvent.ModifierFlags) {
        guard let drag else { return }
        let square = modifiers.contains(.shift)
        let fromCenter = modifiers.contains(.option)
        var p = lastDragPoint
        if session.snapping {
            switch drag {
            case .create, .resize: p = EdgeSnap.snap(p, to: localElementFrames)   // ⌘: edges pull to elements within 6 pt
            case .move: break
            }
        }
        let rect: CGRect = switch drag {
        case let .create(anchor):
            SelectionGeometry.rect(anchor: anchor, to: p, square: square, fromCenter: fromCenter, in: localBounds)
        case let .move(start, original):
            SelectionGeometry.move(original, by: CGVector(dx: p.x - start.x, dy: p.y - start.y), in: localBounds)
        case let .resize(handle, original):
            SelectionGeometry.resize(original, handle: handle, to: p, square: square, fromCenter: fromCenter, in: localBounds)
        }
        session.selection = CaptureSession.Selection(displayID: display.displayID, rect: rect)
    }

    /// Handles are 8 pt; the hit area is a little larger so they are easy to grab.
    private func handle(at p: CGPoint, in rect: CGRect) -> SelectionHandle? {
        let hit: CGFloat = 6
        return SelectionHandle.allCases.first {
            let h = $0.point(in: rect)
            return abs(h.x - p.x) <= hit && abs(h.y - p.y) <= hit
        }
    }

    // MARK: Cursor

    override func cursorUpdate(with event: NSEvent) {
        if ignoredWhileDetached("cursorUpdate") { return }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        if ignoredWhileDetached("mouseMoved") { return }
        session.mouseMoved(on: self)
        let p = convert(event.locationInWindow, from: nil)
        updateCursor(at: p)
        updateLoupe(at: p)
    }

    // MARK: Colour picker loupe

    func updateLoupeAtMouse() {
        if ignoredWhileDetached("updateLoupeAtMouse") { return }
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(p) { updateLoupe(at: p) } else { hideLoupes() }
    }

    func hideLoupes() {
        loupe.isHidden = true
        colourPanel.isHidden = true
    }

    /// Colour mode: the loupe on the pointer with the panel beside it. Only the few pixels shown are read
    /// from the frozen frame. Every other mode shows nothing here (region capture has no magnifier).
    func updateLoupe(at point: CGPoint) {
        if ignoredWhileDetached("updateLoupe") { return }
        let p = SelectionGeometry.clamp(point, to: localBounds)
        let imageSize = CGSize(width: display.image.width, height: display.image.height)
        guard session.mode == .colour,
              let pixel = PixelSampler.pixel(at: p, displaySize: bounds.size, imageSize: imageSize) else {
            hideLoupes()
            return
        }
        session.claimLoupe(self)
        let cells = session.sampler(for: display).grid(center: pixel, count: MagnifierLayout.colour.cells)
        let centre = cells[cells.count / 2]
        let panelSize = colourPanel.update(colour: centre, coordinates: MagnifierStyle.coordinates(p), history: session.colourHistory)
        let frames = MagnifierLayout.colourFrames(cursor: p, panelSize: panelSize, bounds: localBounds)
        loupe.cells = cells
        loupe.frame = frames.loupe
        colourPanel.frame = frames.panel
        loupe.isHidden = false
        colourPanel.isHidden = false
    }

    func updateCursorAtMouse() {
        if ignoredWhileDetached("updateCursorAtMouse") { return }
        guard let window else { return }
        updateCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func updateCursor(at p: CGPoint) {
        if let host = toolbarHost, host.frame.contains(p) {
            NSCursor.arrow.set()
        } else if session.mode == .region, let rect = localSelection, handle(at: p, in: rect) == nil, rect.contains(p) {
            NSCursor.openHand.set()
        } else if session.mode.selectsRegion || session.mode == .colour || session.mode == .measure {
            NSCursor.crosshair.set()   // hidden in colour mode
        } else {
            NSCursor.pointingHand.set()   // window and full screen: one click captures
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if ignoredWhileDetached("keyDown") { return }
        switch event.keyCode {
        case 53:                     // Escape
            session.escape()
            return
        case 36, 76:                 // Return, keypad Enter
            session.captureCurrent()
            return
        case 123, 124, 125, 126:     // ← → ↓ ↑ nudge the selection, whichever display it is on
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta: CGVector = switch event.keyCode {
            case 123: CGVector(dx: -step, dy: 0)
            case 124: CGVector(dx: step, dy: 0)
            case 125: CGVector(dx: 0, dy: step)
            default: CGVector(dx: 0, dy: -step)
            }
            if session.snapping, session.selection == nil, event.keyCode == 125 || event.keyCode == 126 {
                session.elements.step(event.keyCode == 126 ? 1 : -1)   // ⌘↑ larger, ⌘↓ smaller element
            } else if session.arrowsMoveCursor {
                session.moveCursor(by: delta)
            } else {
                session.nudge(by: delta)
            }
            return
        case 33, 30:                 // [ smaller, ] larger element
            if session.levelsActive {
                session.elements.step(event.keyCode == 30 ? 1 : -1)
                return
            }
        case 49:                     // Space
            if session.mode == .window { session.cycleWindowBackground() }
            if session.mode == .colour { session.cycleColourFormat() }
            return
        default:
            break
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "1": session.setMode(.region)
        case "2": session.setMode(.window)
        case "3": session.setMode(.fullScreen)
        case "4": session.setMode(.scrolling)
        case "t": session.cycleTimer()
        case "r": session.repeatLastRegion()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if ignoredWhileDetached("cancelOperation") { return }
        session.escape()
    }
}

// MARK: - Chrome

/// Draws the overlay chrome of Capture.png and Capture-window.png.
final class CaptureChromeView: NSView {
    enum Content: Equatable {
        /// Region selection on this display, if any.
        case region(CGRect?)
        /// Window under the cursor in display-local points, with its label text.
        case window(CGRect?, app: String?, detail: String)
        /// Full screen mode: whether this display is the one under the cursor.
        case display(highlighted: Bool)
        /// Colour and measure modes: the frozen frame as it is, nothing drawn over it.
        case none
        /// Region mode with ⌘ (Capture-element.png): the element under the pointer and its label.
        case element(CGRect, label: String, size: String)
        /// Grab text (Tool-text.png): the selection as a 1.5 pt glow border over a pink tint, no dimming.
        case text(CGRect?)
    }

    var content: Content = .region(nil) { didSet { if content != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        switch content {
        case let .region(selection):
            CaptureDrawing.dim(bounds, except: selection, in: ctx)
            if let s = selection, s.width > 0 || s.height > 0 { drawSelection(s, in: ctx) }
        case let .text(selection):
            if let s = selection, s.width > 0, s.height > 0 { TextGrabStyle.drawSelection(s, in: ctx) }
        case let .window(rect, app, detail):
            CaptureDrawing.dim(bounds, except: rect, in: ctx)
            if let rect {
                CaptureDrawing.glowBorder(rect, width: CaptureStyle.highlightBorder, in: ctx)
                drawWindowLabel(app: app, detail: detail, at: CGPoint(x: rect.minX + CaptureStyle.windowLabelInset,
                                                                       y: rect.minY + CaptureStyle.windowLabelInset), in: ctx)
            }
        case let .display(highlighted):
            if highlighted {
                CaptureDrawing.glowBorder(bounds, width: CaptureStyle.highlightBorder, in: ctx)
            } else {
                CaptureDrawing.dim(bounds, except: nil, in: ctx)
            }
        case .none:
            break
        case let .element(rect, label, size):
            CaptureDrawing.dim(bounds, except: rect, in: ctx)
            CaptureDrawing.glowBorder(rect, width: CaptureStyle.elementBorder, in: ctx)
            drawElementLabel(label: label, size: size, for: rect, in: ctx)
        }
    }

    private func drawSelection(_ s: CGRect, in ctx: CGContext) {
        CaptureDrawing.glowBorder(s, width: CaptureStyle.selectionBorder, in: ctx)

        ctx.setFillColor(CaptureStyle.text.cgColor)
        let size = CaptureStyle.handleSize
        for handle in SelectionHandle.allCases {
            let c = handle.point(in: s)
            let r = CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: CaptureStyle.handleRadius,
                               cornerHeight: CaptureStyle.handleRadius, transform: nil))
        }
        ctx.fillPath()

        let sizePill = pill(CaptureDrawing.run(SelectionGeometry.sizeLabel(for: s), .medium, color: CaptureStyle.text))
        let hintPill = pill(CaptureDrawing.run("Shift + arrows: 10 pt", .regular, color: CaptureStyle.secondary))
        let h = sizePill.size.height
        let total = sizePill.size.width + CaptureStyle.sizeLabelGap + hintPill.size.width

        // Below the bottom-left corner; above the selection or inside it near the display edge.
        var y = s.maxY + CaptureStyle.sizeLabelOffset
        if y + h > bounds.maxY {
            y = s.minY - CaptureStyle.sizeLabelOffset - h
            if y < bounds.minY { y = s.maxY - CaptureStyle.sizeLabelOffset - h }
        }
        let x = min(max(s.minX, bounds.minX), bounds.maxX - total)
        sizePill.draw(at: CGPoint(x: x, y: y), in: ctx)
        hintPill.draw(at: CGPoint(x: x + sizePill.size.width + CaptureStyle.sizeLabelGap, y: y), in: ctx)
    }

    private func pill(_ run: NSAttributedString) -> CaptureDrawing.Pill {
        CaptureDrawing.Pill(runs: [run], padding: CaptureStyle.sizeLabelPadding, gap: 0,
                            radius: CaptureStyle.sizeLabelRadius, fill: CaptureStyle.ink)
    }

    /// Capture-element.png: 12 pt below the element's bottom-left corner; above it, or inside, near the display edge.
    private func drawElementLabel(label: String, size: String, for rect: CGRect, in ctx: CGContext) {
        let pill = CaptureDrawing.Pill(runs: [CaptureDrawing.run(label, .medium, color: CaptureStyle.text),
                                              CaptureDrawing.run(size, .regular, color: CaptureStyle.secondary)],
                                       padding: CaptureStyle.windowLabelPadding, gap: CaptureStyle.windowLabelGap,
                                       radius: CaptureStyle.windowLabelRadius, fill: CaptureStyle.surface)
        let h = pill.size.height
        var y = rect.maxY + CaptureStyle.elementLabelOffset
        if y + h > bounds.maxY {
            y = rect.minY - CaptureStyle.elementLabelOffset - h
            if y < bounds.minY { y = rect.minY + CaptureStyle.elementLabelOffset }
        }
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - pill.size.width)
        pill.draw(at: CGPoint(x: x, y: y), in: ctx)
    }

    private func drawWindowLabel(app: String?, detail: String, at origin: CGPoint, in ctx: CGContext) {
        var runs: [NSAttributedString] = []
        if let app, !app.isEmpty { runs.append(CaptureDrawing.run(app, .medium, color: CaptureStyle.text)) }
        runs.append(CaptureDrawing.run(detail, .regular, color: CaptureStyle.secondary))
        CaptureDrawing.Pill(runs: runs, padding: CaptureStyle.windowLabelPadding, gap: CaptureStyle.windowLabelGap,
                            radius: CaptureStyle.windowLabelRadius, fill: CaptureStyle.surface)
            .draw(at: origin, in: ctx)
    }
}
