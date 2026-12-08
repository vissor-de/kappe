// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import ImageIO
import KappeCore
import KappeShortcuts
import KappeTools
import OSLog
import SwiftUI

/// Pinned captures (Tool-pin.png): any number of floating pins above every window, on every Space.
/// Pins live for the app run only; nothing about them is stored.
@MainActor
final class PinController {
    static let shared = PinController()
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "pin")

    private var pins: [PinWindow] = []

    /// Why a capture's file could not be read: gone, or there but not an image Kappe can open.
    static func unreadable(_ url: URL) -> String {
        FileManager.default.fileExists(atPath: url.path) ? "The file can’t be opened." : "The file is missing. It may have been moved or deleted."
    }

    /// Captures pinned now: the auto cleanup leaves them alone.
    var pinnedIDs: Set<UUID> { Set(pins.map(\.captureID)) }
    private var tracker: Timer?
    private let hint = PinHintWindow()

    // MARK: Entry points

    /// ⌥⌘P and the menu's "Pin last capture": the newest capture.
    func pinLatest() {
        Task {
            let latest: Capture?
            do {
                latest = try await AppServices.captureStore?.recent(limit: 1).first
            } catch {
                Self.log.error("Pin: could not read the Library: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.problem("Couldn’t read the Library", error)
                return
            }
            guard let capture = latest else {
                Self.log.notice("Pin: no captures yet")
                CaptureToast.shared.info("No captures to pin yet")
                return
            }
            await pin(capture)
        }
    }

    /// Shelf and Library: each capture gets its own pin.
    func pin(_ ids: [UUID]) {
        Task {
            for id in ids {
                guard let capture = try? await AppServices.captureStore?.capture(id: id), capture.deletedAt == nil else {
                    Self.log.error("Pin: capture \(id, privacy: .public) is no longer in the Library")
                    CaptureToast.shared.problem("Couldn’t pin the capture", detail: "It’s no longer in the Library.")
                    continue
                }
                await pin(capture)
            }
        }
    }

    /// The rendered library file at its real point size (pixels ÷ the capture's scale), scaled down to
    /// fit 80 % of the screen under the pointer when larger, centred on it.
    private func pin(_ capture: Capture) async {
        let url = capture.fileURL(saveFolder: Settings.shared.saveFolder)
        let loaded = await Task.detached(priority: .userInitiated) { () -> FrozenPinImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return FrozenPinImage(image: image)
        }.value
        guard let image = loaded?.image else {
            Self.log.error("Pin: could not read \(url.path, privacy: .private)")
            CaptureToast.shared.problem("Couldn’t pin the capture", detail: Self.unreadable(url))
            return
        }
        let scale = capture.scale > 0 ? capture.scale : 1
        let natural = CGSize(width: Double(image.width) / scale, height: Double(image.height) / scale)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        let frame = PinGeometry.initialFrame(natural: natural, visible: screen.visibleFrame, cascade: pins.count)
        let pin = PinWindow(captureID: capture.id, fileURL: url, image: image, natural: natural, imageFrame: frame)
        pins.append(pin)
        pin.orderFrontRegardless()   // never takes focus from the app in front
        startTracking()
        // Only the first pin ever shows the hint.
        if !Settings.shared.pinHintShown {
            Settings.shared.pinHintShown = true
            hint.show(on: screen)
        }
    }

    func close(_ pin: PinWindow) {
        pin.tearDown()
        pins.removeAll { $0 === pin }
        if pins.isEmpty { stopTracking() }
    }

    // MARK: Hover

    /// Click-through pins get no mouse events, so hover (the controls bar) and ⌥ (control back) are
    /// polled while any pin is open.
    private func startTracking() {
        guard tracker == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { PinController.shared.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tracker = timer
    }

    private func stopTracking() {
        tracker?.invalidate()
        tracker = nil
    }

    private func tick() {
        let mouse = NSEvent.mouseLocation
        let option = NSEvent.modifierFlags.contains(.option)
        let buttons = NSEvent.pressedMouseButtons
        for pin in pins { pin.updateHover(mouse: mouse, option: option, mouseDown: buttons != 0) }
    }
}

/// A CGImage handed from the loading task to the main actor.
private struct FrozenPinImage: @unchecked Sendable {
    let image: CGImage
}

// MARK: - Style

/// Tool-pin.png values.
enum PinStyle {
    static let radius: CGFloat = 10
    static let outline: CGFloat = 1.5
    static let outlineColor = NSColor(white: 1, alpha: 0.35)
    static let barGap: CGFloat = 8
    static let corner: CGFloat = 14         // corner resize hit area
    static let opacityRange = PinGeometry.opacityRange
    static let sliderWidth: CGFloat = 110
    static let sliderTrack = Color(NSColor(hex: 0x2A2A2A))
}

// MARK: - Window

/// One pin: a borderless, non-activating panel holding the image and its outline. The controls bar
/// is a child window that shows on hover.
final class PinWindow: NSPanel {
    let captureID: UUID
    let fileURL: URL
    let natural: CGSize
    /// The image's rect on screen; the window is the outline wider on every side.
    var imageFrame: CGRect { frame.insetBy(dx: PinStyle.outline, dy: PinStyle.outline) }
    let model = PinModel()
    private let bar: PinBarWindow
    /// Click-through, with ⌥ over the pin: control is back until the pointer leaves the pin and its bar.
    private var override = false
    private var hovered = false

    init(captureID: UUID, fileURL: URL, image: CGImage, natural: CGSize, imageFrame: CGRect) {
        self.captureID = captureID
        self.fileURL = fileURL
        self.natural = natural
        bar = PinBarWindow(model: model)
        super.init(contentRect: imageFrame.insetBy(dx: -PinStyle.outline, dy: -PinStyle.outline),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isMovable = true
        contentView = PinView(image: image, pin: self)
        model.onOpacity = { [weak self] in self?.alphaValue = $0 }
        model.onClickThrough = { [weak self] in self?.setClickThrough($0) }
        model.onClose = { [weak self] in if let self { PinController.shared.close(self) } }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func setImageFrame(_ rect: CGRect) {
        setFrame(rect.insetBy(dx: -PinStyle.outline, dy: -PinStyle.outline), display: true)
        if bar.isVisible { placeBar() }
    }

    // MARK: Actions

    func zoom(by factor: CGFloat, around point: CGPoint) {
        setImageFrame(PinGeometry.zoomed(imageFrame, natural: natural, by: factor, around: point))
    }

    func actualSize() {
        setImageFrame(PinGeometry.actualSize(imageFrame, natural: natural))
    }

    func copyImage() {
        guard let item = ShelfPasteboard.item(for: fileURL) else {
            PinController.log.error("Pin: could not copy \(self.fileURL.path, privacy: .private)")
            CaptureToast.shared.problem("Couldn’t copy the image", detail: PinController.unreadable(fileURL), on: screen)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }

    func openInEditor() { EditorServices.open(captureID) }

    func setClickThrough(_ on: Bool) {
        model.clickThrough = on
        override = false
        ignoresMouseEvents = on
        if on { hideBar() }
    }

    func tearDown() {
        hideBar()
        orderOut(nil)
        close()
    }

    // MARK: Hover

    func updateHover(mouse: CGPoint, option: Bool, mouseDown: Bool) {
        let overPin = frame.contains(mouse)
        var zone = frame
        if bar.isVisible { zone = zone.union(bar.frame) }   // the 8 pt gap between them counts
        let inside = zone.contains(mouse)
        if model.clickThrough {
            if option, overPin { override = true }
            if !inside, !mouseDown { override = false }
        }
        let interactive = !model.clickThrough || override
        if ignoresMouseEvents == interactive { ignoresMouseEvents = !interactive }
        // While a button is held (dragging, resizing, the slider), the bar stays as it is.
        guard !mouseDown else { return }
        let show = inside && interactive
        guard show != hovered else { return }
        hovered = show
        if show { showBar() } else { hideBar() }
    }

    private func showBar() {
        placeBar()
        addChildWindow(bar, ordered: .above)
        bar.orderFront(nil)
    }

    private func hideBar() {
        hovered = false
        guard bar.isVisible || bar.parent != nil else { return }
        removeChildWindow(bar)
        bar.orderOut(nil)
    }

    private func placeBar() {
        let size = bar.fittingSize
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? imageFrame
        let origin = PinGeometry.barOrigin(image: imageFrame, bar: size, visible: visible, gap: PinStyle.barGap)
        bar.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // Escape closes the focused pin
            PinController.shared.close(self)
            return
        }
        super.keyDown(with: event)
    }

    /// ⌘C copies, ⌘W closes, ⌘0 is 100 %, ⌘↑ / ⌘↓ change the opacity by 10 %, ⌘E opens the editor
    /// (AppMenuShortcuts.pinWindow). Here, not in keyDown, so the Library's menus never take them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch Int(event.keyCode) {
        case AppMenuShortcuts.pinMoreOpaque.key.rawValue: changeOpacity(by: 0.1); return true
        case AppMenuShortcuts.pinLessOpaque.key.rawValue: changeOpacity(by: -0.1); return true
        default: break
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": copyImage()
        case "w": PinController.shared.close(self)
        case "0": actualSize()
        case AppMenuShortcuts.pinEdit.character: openInEditor()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// The opacity 10 % up or down; VoiceOver reads the new value.
    func changeOpacity(by step: Double) {
        model.opacity = PinGeometry.opacity(model.opacity, steppedBy: step)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: "Opacity \(Int((model.opacity * 100).rounded())) percent",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    override func cancelOperation(_ sender: Any?) { PinController.shared.close(self) }
}

// MARK: - Image view

/// The image with radius 10 and the 1.5 pt outline outside it. Drag moves, the corners resize with the
/// aspect ratio kept, scroll and pinch zoom around the pointer, double-click returns to 100 %.
private final class PinView: NSView {
    private let image: CGImage
    /// Weak: the window owns this view, and an event or menu item may arrive after it closed.
    private weak var pin: PinWindow?
    private var resizing: PinGeometry.Corner?

    init(image: CGImage, pin: PinWindow) {
        self.image = image
        self.pin = pin
        super.init(frame: .zero)
        // VoiceOver: the pinned image, its opacity, and the keys as actions.
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Pinned capture")
        setAccessibilityHelp("Command Up Arrow: more opaque. Command Down Arrow: less opaque. Command E: open in the editor.")
        setAccessibilityCustomActions([
            action(AppMenuShortcuts.pinMoreOpaque.title) { $0.changeOpacity(by: 0.1) },
            action(AppMenuShortcuts.pinLessOpaque.title) { $0.changeOpacity(by: -0.1) },
            action("Open in Editor") { $0.openInEditor() },
            action("Copy") { $0.copyImage() },
            action("Unpin") { PinController.shared.close($0) },
        ])
    }

    private func action(_ name: String, _ run: @escaping @MainActor (PinWindow) -> Void) -> NSAccessibilityCustomAction {
        NSAccessibilityCustomAction(name: name) { [weak self] in
            MainActor.assumeIsolated {
                guard let pin = self?.pin else { return false }
                run(pin)
                return true
            }
        }
    }

    override func accessibilityValue() -> Any? {
        pin.map { "Opacity \(Int(($0.model.opacity * 100).rounded())) percent" }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: PinStyle.outline, dy: PinStyle.outline)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: PinStyle.radius, cornerHeight: PinStyle.radius, transform: nil))
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        ctx.restoreGState()
        // The CSS outline: 1.5 pt outside the image's rounded edge.
        let half = PinStyle.outline / 2
        let ring = rect.insetBy(dx: -half, dy: -half)
        ctx.addPath(CGPath(roundedRect: ring, cornerWidth: PinStyle.radius + half, cornerHeight: PinStyle.radius + half, transform: nil))
        ctx.setStrokeColor(PinStyle.outlineColor.cgColor)
        ctx.setLineWidth(PinStyle.outline)
        ctx.strokePath()
    }

    override func resetCursorRects() {
        guard #available(macOS 15.0, *) else { return }
        let s = PinStyle.corner
        let corners: [(CGRect, NSCursor.FrameResizePosition)] = [
            (CGRect(x: 0, y: bounds.height - s, width: s, height: s), .topLeft),
            (CGRect(x: bounds.width - s, y: bounds.height - s, width: s, height: s), .topRight),
            (CGRect(x: 0, y: 0, width: s, height: s), .bottomLeft),
            (CGRect(x: bounds.width - s, y: 0, width: s, height: s), .bottomRight),
        ]
        for (rect, position) in corners {
            addCursorRect(rect, cursor: .frameResize(position: position, directions: .all))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let pin else { return }
        if event.clickCount == 2 {
            pin.actualSize()
            return
        }
        if let corner = PinGeometry.corner(at: NSEvent.mouseLocation, in: pin.frame, hit: PinStyle.corner) {
            resizing = corner
            return
        }
        pin.performDrag(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let resizing, let pin else { return }
        pin.setImageFrame(PinGeometry.resize(pin.imageFrame, corner: resizing, to: NSEvent.mouseLocation, natural: pin.natural))
    }

    override func mouseUp(with event: NSEvent) {
        if resizing != nil { window?.invalidateCursorRects(for: self) }
        resizing = nil
    }

    override func scrollWheel(with event: NSEvent) {
        // Tool-pin's hint: "⌘ scroll" resizes; a plain scroll over a pin does nothing.
        let delta = event.scrollingDeltaY
        guard delta != 0, event.modifierFlags.contains(.command), let pin else { return }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 0.01 : 0.1
        pin.zoom(by: exp(delta * step), around: NSEvent.mouseLocation)
        window?.invalidateCursorRects(for: self)
    }

    override func magnify(with event: NSEvent) {
        guard let pin else { return }
        pin.zoom(by: 1 + event.magnification, around: NSEvent.mouseLocation)
        window?.invalidateCursorRects(for: self)
    }

    /// Copy and Open in Editor are not on the design's bar; they live here.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let pin else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Copy", key: "c", modifiers: .command) { [weak pin] in pin?.copyImage() })
        menu.addItem(ClosureMenuItem("Open in Editor", key: AppMenuShortcuts.pinEdit.character, modifiers: .command) { [weak pin] in
            pin?.openInEditor()
        })
        menu.addItem(ClosureMenuItem("Actual Size", key: "0", modifiers: .command) { [weak pin] in pin?.actualSize() })
        menu.addItem(ClosureMenuItem(AppMenuShortcuts.pinMoreOpaque.title, key: AppMenuShortcuts.pinMoreOpaque.character,
                                     modifiers: .command) { [weak pin] in pin?.changeOpacity(by: 0.1) })
        menu.addItem(ClosureMenuItem(AppMenuShortcuts.pinLessOpaque.title, key: AppMenuShortcuts.pinLessOpaque.character,
                                     modifiers: .command) { [weak pin] in pin?.changeOpacity(by: -0.1) })
        menu.addItem(.separator())
        let through = ClosureMenuItem("Click Through") { [weak pin] in
            guard let pin else { return }
            pin.setClickThrough(!pin.model.clickThrough)
        }
        through.state = pin.model.clickThrough ? .on : .off
        menu.addItem(through)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Unpin", key: "w", modifiers: .command) { [weak pin] in
            if let pin { PinController.shared.close(pin) }
        })
        return menu
    }
}

// MARK: - Controls bar

@MainActor
@Observable
final class PinModel {
    var opacity: Double = 1 { didSet { onOpacity(opacity) } }
    var clickThrough = false
    @ObservationIgnored var onOpacity: (Double) -> Void = { _ in }
    @ObservationIgnored var onClickThrough: (Bool) -> Void = { _ in }
    @ObservationIgnored var onClose: () -> Void = {}
}

private final class PinBarWindow: NSPanel {
    init(model: PinModel) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        let host = NSHostingView(rootView: PinBar(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
    }

    override var canBecomeKey: Bool { false }

    var fittingSize: CGSize { contentView?.fittingSize ?? .zero }
}

/// Tool-pin.png: "Opacity", a 110 × 4 slider with a 16 pt knob, "72%", Click through, Unpin.
/// Gap 12, padding 6/8/6/14, radius 12.
private struct PinBar: View {
    @Bindable var model: PinModel

    var body: some View {
        HStack(spacing: 12) {
            Text("Opacity")
                .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 12))
                .foregroundStyle(Color(CaptureStyle.secondary))
            OpacitySlider(value: $model.opacity)
            Text("\(Int((model.opacity * 100).rounded()))%")
                .font(.custom(CaptureStyle.Weight.medium.rawValue, fixedSize: 12))
                .foregroundStyle(Color(CaptureStyle.text))
                .frame(width: 32, alignment: .leading)
            Button { model.onClickThrough(!model.clickThrough) } label: {
                HStack(spacing: 6) {
                    Icon("pointer", size: 14)
                    Text("Click through")
                }
                // On (not designed): the light primary style of Tool-text's "Keep as text", 12 / 600.
                .font(.custom((model.clickThrough ? CaptureStyle.Weight.semibold : .medium).rawValue, fixedSize: 12))
                .foregroundStyle(Color(model.clickThrough ? CaptureStyle.ink : CaptureStyle.text))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(model.clickThrough ? CaptureStyle.text : CaptureStyle.track)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Click through")
            .help("Clicks pass through the pin. Hold ⌥ over it to get control back.")
            Button(action: model.onClose) {
                Icon("x", size: 15)
                    .foregroundStyle(Color(CaptureStyle.text))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Unpin")
            .help("Unpin")
        }
        .padding(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 8))
        .modifier(PanelBackground(radius: 12))
        .fixedSize()
    }
}

private struct OpacitySlider: View {
    @Binding var value: Double

    private let width = PinStyle.sliderWidth
    private var fraction: CGFloat { CGFloat(value) }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(PinStyle.sliderTrack).frame(width: width, height: 4)
            Capsule().fill(Color(CaptureStyle.text)).frame(width: width * fraction, height: 4)
            Circle().fill(Color(CaptureStyle.text)).frame(width: 16, height: 16)
                .offset(x: width * fraction - 8)
        }
        .frame(width: width, height: 16)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let raw = Double(drag.location.x / width)
            value = min(max(raw, PinStyle.opacityRange.lowerBound), PinStyle.opacityRange.upperBound)
        })
        .accessibilityElement()
        .accessibilityLabel("Opacity")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            value = PinGeometry.opacity(value, steppedBy: direction == .increment ? 0.1 : -0.1)
        }
    }
}

// MARK: - Hint

/// Tool-pin.png's bottom bar, "Pinned above every window  Drag move  ⌘ scroll resize", shown for a few
/// seconds when the first pin ever opens (Settings.pinHintShown), 40 pt above the bottom of its screen. It takes no clicks.
@MainActor
private final class PinHintWindow {
    private var window: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(on screen: NSScreen) {
        let panel = window ?? make()
        window = panel
        let size = panel.contentView?.fittingSize ?? .zero
        let frame = screen.frame
        panel.setFrame(CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.minY + CaptureStyle.toolbarBottom,
                              width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated {
                    if panel.alphaValue == 0 { panel.orderOut(nil) }
                }
            }
        }
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PinHint())
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }
}

private struct PinHint: View {
    var body: some View {
        HStack(spacing: 10) {
            HintText(text: "Pinned above every window")
            HintKey(text: "Drag")
            HintText(text: "move")
            HintKey(text: "⌘ scroll")
            HintText(text: "resize")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .modifier(PanelBackground(radius: 12))
        .fixedSize()
    }
}
