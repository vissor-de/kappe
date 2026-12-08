// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShelf
import SwiftUI

/// The toast from Shelf.png / Shelf-light.png: bottom centre of the capture's display, 40 pt up,
/// gone after 2.5 s. Clicks pass through and it never takes focus.
@MainActor
final class CaptureToast {
    static let shared = CaptureToast()
    static let duration: Duration = .milliseconds(2500)

    enum Message {
        case saved(copied: Bool, size: CGSize)
        case failed(String)
        /// The error style with its own message (no "Couldn’t save" title). Only for something that failed.
        case error(String)
        /// Not an error: nothing went wrong, there is just nothing to do ("No text found"). The neutral
        /// info badge, never the danger colour.
        case info(String, detail: String?)
        /// The error style with a title and a plain reason (PlainError): "Couldn’t pin the capture  The file is missing."
        case problem(String, detail: String?)
        /// Copy-ai.png. `description` is the Apple Intelligence description (Phase 10); nil leaves that line out.
        case copiedForAI(count: Int, size: CGSize, description: String?)
        /// The colour picker or the measure tool copied `value`: "Colour copied  #7B61FF".
        case copied(title: String, value: String)
        /// Shelf-light.png: Apple Intelligence named the capture just taken.
        case savedAs(title: String)
        /// Keep as text saved a note: "Kept as text" and the note's title.
        case keptAsText(title: String)
    }

    private var window: NSWindow?
    private var dismissal: Task<Void, Never>?

    /// Window number while on screen, so a new capture can wait for it to be gone.
    var windowNumber: Int? { window?.isVisible == true ? window?.windowNumber : nil }

    func show(_ message: Message, on screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main else { return }
        hide()
        let host: NSView
        if case let .copiedForAI(count, size, description) = message {
            host = NSHostingView(rootView: CopyForAIToastView(count: count, size: size, description: description))
            (host as? NSHostingView<CopyForAIToastView>)?.sizingOptions = []
        } else {
            let view = NSHostingView(rootView: ToastView(message: message))
            view.sizingOptions = []
            host = view
        }
        let size = host.fittingSize
        let frame = CGRect(x: (screen.frame.midX - size.width / 2).rounded(),
                           // 40 pt above the bottom, above the Dock when it is there (visibleFrame).
                           y: screen.visibleFrame.minY + CaptureStyle.toolbarBottom,
                           width: size.width, height: size.height)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.contentView = host
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        Benchmark.conceal(window)
        window.orderFrontRegardless()
        self.window = window
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: Self.duration)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// Information that is not a failure, on the screen under the pointer when none is given.
    func info(_ title: String, detail: String? = nil, on screen: NSScreen? = nil) {
        let screen = screen ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        show(.info(title, detail: detail), on: screen)
    }

    /// A failure the user should know about, on the screen under the pointer when none is given.
    func problem(_ title: String, _ error: Error? = nil, detail: String? = nil, on screen: NSScreen? = nil) {
        let screen = screen ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        show(.problem(title, detail: detail ?? error.map(PlainError.message)), on: screen)
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        window?.orderOut(nil)
        window = nil
    }
}

/// Shelf.png: gap 10, padding 10/16/10/12, radius 12, 1 px border; a 22 pt round badge with a
/// 14 pt check, the message in 13/500 and the size in the secondary colour, 400.
private struct ToastView: View {
    let message: CaptureToast.Message

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            badge
            Text(text)
                .font(.custom("Geist-Medium", fixedSize: 13))
                .foregroundStyle(ToastStyle.text)
            if let detail {
                Text(detail)
                    .font(.custom("Geist-Regular", fixedSize: 13))
                    .foregroundStyle(ToastStyle.secondary)
            }
            if case .savedAs = message {
                // Shelf-light.png: a 1 × 14 divider, then the 12 pt sparkles and "Apple Intelligence" 11/500, 5 apart.
                Rectangle()
                    .fill(ToastStyle.border)
                    .frame(width: 1, height: 14)
                HStack(spacing: 5) {
                    Icon("sparkles", size: 12)
                    Text("Apple Intelligence").font(.custom("Geist-Medium", fixedSize: 11))
                }
                .foregroundStyle(ToastStyle.secondary)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 16))
        .padding(1)
        .background(shape.fill(ToastStyle.fill))
        .overlay(shape.strokeBorder(ToastStyle.border, lineWidth: 1))
    }

    /// Errors: a cross on Danger. Information: Tabler info-circle in the neutral Ink 2, at the badge's 22 pt.
    /// Everything else: the design's check.
    @ViewBuilder
    private var badge: some View {
        switch message {
        case .failed, .error, .problem:
            Icon("x-bold", size: 14)
                .foregroundStyle(ToastStyle.failedIcon)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.danger))
        case .info:
            Icon("info-circle", size: 22)
                .foregroundStyle(Theme.ink2)
                .frame(width: 22, height: 22)
        default:
            Icon("check-bold", size: 14)
                .foregroundStyle(ToastStyle.badgeIcon)
                .frame(width: 22, height: 22)
                .background(Circle().fill(ToastStyle.badgeFill))
        }
    }

    private var text: String {
        switch message {
        case let .saved(copied, _): copied ? "Copied and saved to Library" : "Saved to Library"
        case .failed: "Couldn’t save the capture"
        case let .error(text): text
        case let .info(title, _): title
        case let .problem(title, _): title
        case .copiedForAI: "Copied for AI"
        case let .copied(title, _): title
        case let .savedAs(title): "Saved as “\(title)”"
        case .keptAsText: "Kept as text"
        }
    }

    private var detail: String? {
        switch message {
        case let .saved(_, size): "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        case let .failed(reason): reason
        case .error: nil
        case let .info(_, detail): detail
        case let .problem(_, detail): detail
        case let .copiedForAI(_, size, _): "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        case let .copied(_, value): value
        case .savedAs: nil
        case let .keptAsText(title): title.isEmpty ? nil : title
        }
    }
}

/// Copy-ai.png: 460 pt wide, padding 14/16, radius 14, 1 px border, rows 10 apart. Top row: the 22 pt check
/// badge, "Copied for AI" 13/600 and the final size 12 in the secondary colour. Then the description
/// (12/18, secondary; Phase 10) and a row with "Apple Intelligence" (11/500 with a 12 pt sparkles icon,
/// only with a description) and "Paste anywhere" 12, secondary.
private struct CopyForAIToastView: View {
    let count: Int
    let size: CGSize
    let description: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Icon("check-bold", size: 14)
                    .foregroundStyle(ToastStyle.badgeIcon)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(ToastStyle.badgeFill))
                // Copy-ai: the title fills the row and may wrap; the size stays on one line.
                Text(title)
                    .font(.custom("Geist-SemiBold", fixedSize: 13))
                    .foregroundStyle(ToastStyle.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(detail)
                    .font(.custom("Geist-Regular", fixedSize: 12))
                    .foregroundStyle(ToastStyle.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let description {
                Text(description)
                    .font(.custom("Geist-Regular", fixedSize: 12))
                    .lineSpacing(Theme.lineSpacing(18, size: 12))
                    .foregroundStyle(ToastStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if description != nil {
                    HStack(spacing: 5) {
                        Icon("sparkles", size: 12)
                        Text("Apple Intelligence").font(.custom("Geist-Medium", fixedSize: 11))
                    }
                    .foregroundStyle(ToastStyle.secondary)
                }
                Spacer(minLength: 0)
                Text("Paste anywhere")
                    .font(.custom("Geist-Regular", fixedSize: 12))
                    .foregroundStyle(ToastStyle.secondary)
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .padding(1)   // the 1 pt border sits outside the padding, inside the 460 (border-box)
        .frame(width: 460)
        .background(shape.fill(ToastStyle.fill))
        .overlay(shape.strokeBorder(ToastStyle.border, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        let base = count > 1 ? "Copied \(count) captures for AI" : "Copied for AI"
        return description == nil ? base : base + " with description"
    }

    /// The final size; for several captures the largest.
    private var detail: String { "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))" }
}

/// Toast colours of Shelf.png (dark) and Shelf-light.png (light).
private enum ToastStyle {
    static let fill = dynamic(light: (0xFFFFFF, 0.96), dark: (0x2C2C2E, 0.95))
    static let border = dynamic(light: (0xE6E1DF, 1), dark: (0xFFFFFF, 0.08))
    static let text = dynamic(light: (0x0B0B0B, 1), dark: (0xF7F4F2, 1))
    /// Dark: #A8A3A6 from the design; light: ink2 #5E595C, as the light design's secondary text.
    static let secondary = dynamic(light: (0x5E595C, 1), dark: (0xA8A3A6, 1))
    static let badgeFill = dynamic(light: (0x0B0B0B, 1), dark: (0xF7F4F2, 1))
    static let badgeIcon = dynamic(light: (0xFFFFFF, 1), dark: (0x0B0B0B, 1))
    /// The cross on the Danger badge (not designed): white on #D93A3F, but #0B0B0B on dark mode's lighter
    /// #FF6961, where white reads poorly (about 2.6 : 1).
    static let failedIcon = dynamic(light: (0xFFFFFF, 1), dark: (0x0B0B0B, 1))

    private static func dynamic(light: (UInt32, CGFloat), dark: (UInt32, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (hex, alpha) = isDark ? dark : light
            return NSColor(hex: hex).withAlphaComponent(alpha)
        })
    }
}

extension CaptureTrash {
    /// Delete in the Shelf or Library: the captures that stayed, said once.
    @MainActor
    static func report(_ failures: Failures, on screen: NSScreen?) {
        guard failures.count > 0 else { return }
        let title = failures.count == 1 ? "Couldn’t move the capture to the Trash"
            : "Couldn’t move \(failures.count) captures to the Trash"
        CaptureToast.shared.problem(title, failures.first, on: screen)
    }
}
