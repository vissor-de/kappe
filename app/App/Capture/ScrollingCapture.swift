// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeCapture
import Observation
import OSLog
import SwiftUI

/// The scrolling state of Scrolling.png. After the region is selected the overlay closes; the region
/// keeps its frame and the dim around it, and clicks and scrolling reach the app beneath (the frame
/// window ignores the mouse). Kappe captures the region about 8 times a second, leaving out its own
/// windows, and stitches the frames as they come (ScrollCaptureEngine). The preview panel shows the
/// result so far; Return or Done finishes, Escape cancels.
@MainActor
final class ScrollingCapture {
    /// The preview box of Scrolling.png in points: 200 wide panel, 12 padding, 1 px border.
    static let previewSize = CGSize(width: 174, height: 560)
    static let interval: Duration = .milliseconds(125)
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "scrolling")

    let screen: NSScreen
    let displayID: CGDirectDisplayID
    /// Display-local points, top-left origin.
    let rect: CGRect
    private let capturer: DisplayCapturer
    private let onFinish: (FrozenImage?) -> Void
    private let onError: (Error) -> Void
    private let model = ScrollingModel()
    private let engine: ScrollCaptureEngine
    private var frameWindow: NSWindow?
    private var panel: ScrollingPanel?
    private var loop: Task<Void, Never>?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var ending = false

    init(screen: NSScreen, displayID: CGDirectDisplayID, rect: CGRect, capturer: DisplayCapturer,
         onFinish: @escaping (FrozenImage?) -> Void, onError: @escaping (Error) -> Void) {
        self.screen = screen
        self.displayID = displayID
        self.rect = rect
        self.capturer = capturer
        self.onFinish = onFinish
        self.onError = onError
        let scale = screen.backingScaleFactor
        engine = ScrollCaptureEngine(previewSize: CGSize(width: Self.previewSize.width * scale,
                                                         height: Self.previewSize.height * scale))
        model.size = CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
        model.onDone = { [weak self] in self?.done() }
    }

    func start() {
        showWindows()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 36, 76: done()       // Return, keypad Enter
            case 53: cancel()         // Escape
            default: return event
            }
            return nil
        }
        // A click passes through to the app beneath and takes the keyboard with it; the panel takes it
        // back so Return and Escape keep working (mouse monitors need no permission).
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel?.makeKey() }
        }
        let capturer = capturer, engine = engine, displayID = displayID, rect = rect
        let scale = screen.backingScaleFactor
        loop = Task { [weak self] in
            let region: RegionCapture
            do {
                region = try await capturer.regionCapture(displayID, rect: rect, scale: scale,
                                                          excludingBundleID: Bundle.main.bundleIdentifier)
            } catch {
                self?.fail(error)
                return
            }
            var failures = 0
            while !Task.isCancelled {
                let started = ContinuousClock.now
                do {
                    let image = try await region.frame()
                    let update = await engine.add(FrozenImage(image))
                    guard !Task.isCancelled else { break }
                    failures = 0
                    self?.apply(update)
                    if update.reachedLimit { break }
                } catch {
                    failures += 1
                    Self.log.error("Scrolling frame failed: \(error.logSummary, privacy: .public)")
                    if failures >= 8 {   // a second of failures: give up
                        self?.fail(error)
                        return
                    }
                }
                try? await Task.sleep(until: started + Self.interval, clock: .continuous)
            }
        }
    }

    /// Return or Done: the stitched image goes the normal saving way.
    func done() {
        guard !ending else { return }
        ending = true
        let loop = loop, engine = engine
        Task {
            loop?.cancel()
            await loop?.value          // the frame being stitched finishes first
            let image = await engine.finish()
            close()
            Self.log.notice("Scrolling capture done: \(image?.image.width ?? 0, privacy: .public)×\(image?.image.height ?? 0, privacy: .public) px, \(self.model.frames, privacy: .public) frames")
            onFinish(image)
        }
    }

    /// Escape: nothing is saved.
    func cancel() {
        guard !ending else { return }
        ending = true
        loop?.cancel()
        close()
        onFinish(nil)
    }

    /// A display change: what was stitched so far is saved (it stays valid); with nothing yet, as Escape.
    func endKeepingWhatWasStitched() {
        if model.frames > 0 { done() } else { cancel() }
    }

    private func fail(_ error: Error) {
        guard !ending else { return }
        // Frames stopped coming (screen locked, display asleep): what was stitched is kept, not thrown away.
        if model.frames > 0 {
            done()
            return
        }
        ending = true
        loop?.cancel()
        close()
        onError(error)
        onFinish(nil)
    }

    private func apply(_ update: ScrollCaptureEngine.Update) {
        guard !ending, update.width > 0 else { return }
        model.size = CGSize(width: update.width, height: update.height)
        model.frames = update.frames
        model.seams = update.seams
        model.resultWidth = update.width
        if let preview = update.preview { model.preview = preview }
        model.note = Self.note(update)
        panel?.fit()
    }

    /// The line under the size: the height limit, or which sticky bands were kept once.
    static func note(_ update: ScrollCaptureEngine.Update) -> String? {
        if update.reachedLimit {
            return "Stopped at the \(ScrollingModel.number(ScrollStitcher.maxHeight)) px limit"
        }
        let minimum = 8   // a few identical rows at an edge are not a sticky band
        switch (update.stickyTop >= minimum, update.stickyBottom >= minimum) {
        case (true, true): return "Sticky header and footer kept once"
        case (true, false): return "Sticky header kept once"
        case (false, true): return "Sticky footer kept once"
        case (false, false): return nil
        }
    }

    // MARK: Windows

    private func showWindows() {
        let frame = screen.frame
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.level = .statusBar                  // above the menu bar; app menus and pop-ups stay above
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true           // clicks and scrolling reach the app beneath
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let view = ScrollingFrameView(frame: CGRect(origin: .zero, size: frame.size), region: rect)
        window.contentView = view
        let hint = NSHostingView(rootView: ScrollingHint())
        hint.sizingOptions = []
        let hintSize = hint.fittingSize
        hint.frame = CGRect(origin: Self.hintOrigin(size: hintSize, region: rect, bounds: frame.size), size: hintSize)
        view.addSubview(hint)
        window.orderFrontRegardless()
        frameWindow = window

        let panel = ScrollingPanel(model: model) { [rect, screen] size in
            Self.panelFrame(size: size, region: rect, screen: screen.frame)
        }
        panel.fit()
        panel.orderFrontRegardless()
        panel.makeKey()
        self.panel = panel
    }

    private func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        keyMonitor = nil
        mouseMonitor = nil
        frameWindow?.orderOut(nil)
        panel?.orderOut(nil)
        frameWindow = nil
        panel = nil
    }

    // MARK: Placement (outside the region)

    static let panelInset = CGPoint(x: 24, y: 52)   // right: 24px; top: 52px
    static let hintBottom: CGFloat = 40               // bottom: 40px, centred

    /// Scrolling.png: the panel's top right corner 24 pt from the right and 52 pt from the top. When that
    /// covers the region it goes beside the region (left first, then right), else stays.
    /// `region`: display-local, top-left; returns AppKit screen coordinates.
    static func panelFrame(size: CGSize, region: CGRect, screen: CGRect) -> CGRect {
        let top = panelInset.y
        let candidates = [screen.width - panelInset.x - size.width,
                          region.minX - panelInset.x - size.width,
                          region.maxX + panelInset.x]
        let local = candidates
            .map { CGRect(x: $0, y: top, width: size.width, height: size.height) }
            .first { $0.minX >= 0 && $0.maxX <= screen.width && !$0.intersects(region) }
            ?? CGRect(x: candidates[0], y: top, width: size.width, height: size.height)
        return CGRect(x: screen.minX + local.minX, y: screen.maxY - local.maxY, width: size.width, height: size.height)
    }

    /// The hint 40 pt above the bottom, centred; below or above the region when that covers it.
    /// Flipped view coordinates (top-left), as ScrollingFrameView.
    static func hintOrigin(size: CGSize, region: CGRect, bounds: CGSize) -> CGPoint {
        let x = ((bounds.width - size.width) / 2).rounded()
        let gap: CGFloat = 12
        let candidates = [bounds.height - hintBottom - size.height, region.maxY + gap, region.minY - gap - size.height]
        let y = candidates.first { y in
            let r = CGRect(x: x, y: y, width: size.width, height: size.height)
            return r.minY >= 0 && r.maxY <= bounds.height && !r.intersects(region)
        } ?? candidates[0]
        return CGPoint(x: x, y: y.rounded())
    }
}

// MARK: - Frame

/// The dim outside the region and the glow border inside its edge (as region capture draws them).
private final class ScrollingFrameView: NSView {
    let region: CGRect

    init(frame: CGRect, region: CGRect) {
        self.region = region
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        CaptureDrawing.dim(bounds, except: region, in: ctx)
        CaptureDrawing.glowBorder(region, width: CaptureStyle.selectionBorder, in: ctx)
    }
}

/// "Scroll to capture more  Return finish  Esc cancel": gap 10, padding 10 × 16, radius 12.
private struct ScrollingHint: View {
    var body: some View {
        HStack(spacing: 10) {
            HintText(text: "Scroll to capture more")
            HintKey(text: "Return")
            HintText(text: "finish")
            HintKey(text: "Esc")
            HintText(text: "cancel")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .modifier(PanelBackground(radius: 12))
        .fixedSize()
    }
}

// MARK: - Preview panel

@MainActor
@Observable
final class ScrollingModel {
    /// Size of the result in pixels (the region's size before the first frame).
    var size: CGSize = .zero
    var frames = 0
    var seams: [Int] = []
    var resultWidth = 0
    var preview: CGImage?
    var note: String?
    @ObservationIgnored var onDone: () -> Void = {}

    /// "1000 × 3,240 px"
    var sizeText: String { "\(Self.number(Int(size.width))) × \(Self.number(Int(size.height))) px" }

    static func number(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

/// Takes the keyboard without activating Kappe, so the app being scrolled stays in front.
final class ScrollingPanel: NSPanel {
    private let host: NSHostingView<ScrollingPreview>
    private let place: (CGSize) -> CGRect

    init(model: ScrollingModel, place: @escaping (CGSize) -> CGRect) {
        host = NSHostingView(rootView: ScrollingPreview(model: model))
        host.sizingOptions = []
        self.place = place
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = host
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Sizes the panel to its content (the note line comes and goes).
    func fit() {
        host.layoutSubtreeIfNeeded()
        let frame = place(host.fittingSize)
        if frame != self.frame { setFrame(frame, display: true) }
    }
}

/// Scrolling.png's panel: width 200, padding 12, radius 14, gap 10.
private struct ScrollingPreview: View {
    let model: ScrollingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Stitched so far")
                    .font(.custom(CaptureStyle.Weight.semibold.rawValue, fixedSize: 12))
                    .foregroundStyle(Color(CaptureStyle.text))
                Spacer(minLength: 8)
                Text("\(model.frames) of ?")
                    .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 11))
                    .foregroundStyle(Color(CaptureStyle.secondary))
            }
            PreviewBox(model: model)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.sizeText)
                    .font(.custom(CaptureStyle.Weight.semibold.rawValue, fixedSize: 13))
                    .foregroundStyle(Color(CaptureStyle.text))
                    .monospacedDigit()
                if let note = model.note {
                    Text(note)
                        .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 11))
                        .foregroundStyle(Color(CaptureStyle.secondary))
                }
            }
            Button(action: model.onDone) {
                Text("Done")
                    .font(.custom(CaptureStyle.Weight.semibold.rawValue, fixedSize: 13))
                    .foregroundStyle(Color(CaptureStyle.ink))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(CaptureStyle.text)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: ScrollingCapture.previewSize.width + 24)
        .modifier(PanelBackground(radius: 14))
        .fixedSize()
    }
}

/// White box 560 tall, radius 8: the result top-aligned at the box width, seam lines
/// rgba(244,63,114,.7) where frames join, a 120 pt fade to white at the bottom.
private struct PreviewBox: View {
    let model: ScrollingModel
    static let seam = Color(.sRGB, red: 244 / 255, green: 63 / 255, blue: 114 / 255, opacity: 0.7)

    var body: some View {
        let size = ScrollingCapture.previewSize
        let scale = model.resultWidth > 0 ? size.width / CGFloat(model.resultWidth) : 0
        ZStack(alignment: .topLeading) {
            Color.white
            if let preview = model.preview {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: CGFloat(preview.height) * size.width / CGFloat(max(1, preview.width)))
            }
            ForEach(model.seams.dropFirst().filter { CGFloat($0) * scale < size.height }, id: \.self) { seam in
                Rectangle().fill(Self.seam)
                    .frame(width: size.width, height: 1)
                    .offset(y: (CGFloat(seam) * scale).rounded())
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [Color.white.opacity(0), .white], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
