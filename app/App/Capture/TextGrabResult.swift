// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeCapture
import KappeTools
import KappeVision
import OSLog
import SwiftUI

/// Tool-text.png values.
enum TextGrabStyle {
    static let selectionBorder: CGFloat = 1.5
    static let selectionFill = NSColor(srgbRed: 242 / 255, green: 193 / 255, blue: 221 / 255, alpha: 0.12)
    static let lineFill = NSColor(srgbRed: 252 / 255, green: 203 / 255, blue: 69 / 255, alpha: 0.28)
    static let lineRadius: CGFloat = 4
    static let panelWidth: CGFloat = 480
    static let panelGap: CGFloat = 16            // below the selection
    /// How long the result stays when the pointer is not on it.
    static let lifetime: Duration = .seconds(8)

    /// The selection: pink tint with the glow border inside its edge. `ctx` has a top-left origin.
    static func drawSelection(_ rect: CGRect, in ctx: CGContext) {
        ctx.setFillColor(selectionFill.cgColor)
        ctx.fill(rect)
        CaptureDrawing.glowBorder(rect, width: selectionBorder, in: ctx)
    }
}

/// Grab text after the overlay closed: reads the crop off the main thread, copies the text with its
/// line breaks, and shows Tool-text.png's result over the selection. Nothing is saved unless Keep as
/// text is chosen: then the region becomes a capture and the text its note.
@MainActor
final class TextGrabController {
    static let shared = TextGrabController()
    private let log = Logger(subsystem: "pro.kappe.Kappe", category: "grab-text")
    private var result: TextGrabResultWindows?

    func recognize(_ image: CGImage, selection: CGRect, on screen: NSScreen?, scale: Double, source: SourceApp?) {
        result?.close()
        result = nil
        let crop = SendableImage(image: image)
        Task {
            let started = ContinuousClock.now
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try TextRecognizer.recognizeLines(crop.image) }
            }.value
            switch outcome {
            case let .success(found):
                let lines = found.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
                log.notice("Grab text: \(lines.count, privacy: .public) line(s) in \(CaptureCoordinator.ms(ContinuousClock.now - started), privacy: .public) ms")
                guard !lines.isEmpty else {
                    CaptureToast.shared.show(.info("No text found", detail: nil), on: screen)
                    return
                }
                let texts = lines.map(\.text)
                Self.copy(TextGrab.withLineBreaks(texts))
                show(lines: lines, selection: selection, screen: screen) {
                    NoteService.shared.keepGrabbedText(TextGrab.withLineBreaks(texts), image: crop.image, scale: scale,
                                                       source: source, screen: screen)
                }
            case let .failure(error):
                log.error("Grab text failed: \(error.logSummary, privacy: .public)")
                CaptureToast.shared.show(.error("Could not read the text"), on: screen)
            }
        }
    }

    private func show(lines: [TextRecognizer.Line], selection: CGRect, screen: NSScreen?, keepAsText: @escaping () -> Void) {
        let windows = TextGrabResultWindows(lines: lines, selection: selection,
                                            screen: screen ?? NSScreen.main, keepAsText: keepAsText) { [weak self] in
            self?.result?.close()
            self?.result = nil
        }
        result = windows
        windows.show()
    }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct SendableImage: @unchecked Sendable {
    let image: CGImage
}

// MARK: - Windows

/// The selection with its line highlights (clicks pass through) and the result panel under it.
@MainActor
private final class TextGrabResultWindows {
    private let highlight: NSPanel
    private let panel: ResultPanel
    private var monitors: [Any] = []
    private var expiry: Task<Void, Never>?
    private let onClose: () -> Void

    init(lines: [TextRecognizer.Line], selection: CGRect, screen: NSScreen?, keepAsText: @escaping () -> Void,
         onClose: @escaping () -> Void) {
        self.onClose = onClose
        let texts = lines.map(\.text)

        let view = HighlightView(rects: TextGrab.highlights(lines.map(\.box), selectionSize: selection.size))
        highlight = Self.panel(frame: selection, view: view)
        highlight.ignoresMouseEvents = true

        panel = ResultPanel()
        let content = TextGrabResultView(
            title: TextGrab.title(lineCount: texts.count),
            preview: TextGrab.oneLine(texts),   // Tool-text: the lines as one wrapping paragraph
            copyOneLine: { TextGrabController.copy(TextGrab.oneLine(texts)); onClose() },
            keepLineBreaks: { TextGrabController.copy(TextGrab.withLineBreaks(texts)); onClose() },
            keepAsText: { keepAsText(); onClose() })
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        panel.onEscape = onClose
        let size = host.fittingSize
        let visible = screen?.visibleFrame ?? selection
        // Left-aligned with the selection, 16 pt below it; above it when there is no room below.
        var origin = CGPoint(x: selection.minX, y: selection.minY - TextGrabStyle.panelGap - size.height)
        if origin.y < visible.minY { origin.y = min(selection.maxY + TextGrabStyle.panelGap, visible.maxY - size.height) }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        panel.setFrame(CGRect(origin: origin, size: size).integral, display: false)
    }

    func show() {
        highlight.orderFrontRegardless()
        panel.orderFrontRegardless()   // the app the user was in keeps focus
        // A click anywhere else, or time passing with the pointer away, closes the result.
        let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClose() }
        }
        let inside = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.onClose() }
            }
            return event
        }
        monitors = [outside, inside].compactMap { $0 }
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: TextGrabStyle.lifetime)
            guard let self, !Task.isCancelled else { return }
            if NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) {
                scheduleExpiry()
            } else {
                onClose()
            }
        }
    }

    func close() {
        expiry?.cancel()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        highlight.orderOut(nil)
        panel.orderOut(nil)
    }

    private static func panel(frame: CGRect, view: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = view
        return panel
    }
}

/// Becomes key only when clicked, so Esc closes it then.
private final class ResultPanel: NSPanel {
    var onEscape: () -> Void = {}

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}

/// The selection border and tint with one highlight per recognised line (radius 4).
private final class HighlightView: NSView {
    private let rects: [CGRect]

    init(rects: [CGRect]) {
        self.rects = rects
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        TextGrabStyle.drawSelection(bounds, in: ctx)
        ctx.setFillColor(TextGrabStyle.lineFill.cgColor)
        for rect in rects {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: TextGrabStyle.lineRadius, cornerHeight: TextGrabStyle.lineRadius,
                               transform: nil))
        }
        ctx.fillPath()
    }
}

// MARK: - Panel content

/// Tool-text.png's panel: width 480, padding 16, radius 14, gap 12. A 22 pt check badge with
/// "4 lines copied" (13/600), the text (12/18, secondary), then Copy as one line, Keep line breaks
/// and, on the right, Keep as text.
private struct TextGrabResultView: View {
    let title: String
    let preview: String
    let copyOneLine: () -> Void
    let keepLineBreaks: () -> Void
    let keepAsText: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Icon("check-bold", size: 14)
                    .foregroundStyle(Color(CaptureStyle.ink))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color(CaptureStyle.text)))
                Text(title)
                    .font(.custom(CaptureStyle.Weight.semibold.rawValue, fixedSize: 13))
                    .foregroundStyle(Color(CaptureStyle.text))
            }
            Text(preview)
                .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 12))
                .lineSpacing(Theme.lineSpacing(18, size: 12))
                .foregroundStyle(Color(CaptureStyle.secondary))
                .lineLimit(8)
                .truncationMode(.tail)
                .padding(.vertical, Theme.lineSpacing(18, size: 12) / 2)   // CSS line-height 18 half-leading
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                secondary("Copy as one line", action: copyOneLine)
                secondary("Keep line breaks", action: keepLineBreaks)
                Spacer(minLength: 0)
                Button(action: keepAsText) {
                    HStack(spacing: 6) {
                        Icon("file-text", size: 14)
                        Text("Keep as text")
                    }
                    .font(.custom(CaptureStyle.Weight.semibold.rawValue, fixedSize: 12))
                    .foregroundStyle(Color(CaptureStyle.ink))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(CaptureStyle.text)))
                }
                .buttonStyle(.plain)
                .help("Save the screenshot with this text as a note in the Library")
            }
        }
        .padding(16)
        .frame(width: TextGrabStyle.panelWidth - 2, alignment: .leading)
        .modifier(PanelBackground(radius: 14))
        .fixedSize()
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.custom(CaptureStyle.Weight.medium.rawValue, fixedSize: 12))
                .foregroundStyle(Color(CaptureStyle.text))
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(CaptureStyle.track)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
