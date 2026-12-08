// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import KappeCapture
import Observation
import SwiftUI

/// The self-timer countdown of Capture-timer.png. Dims every display below the menu bar, shows
/// the number on the target display and lets clicks through, so menus can be opened meanwhile.
/// Escape cancels; at zero the windows close and `onFire` takes a fresh capture.
@MainActor
final class CountdownController {
    @MainActor @Observable final class Model {
        var remaining: Int
        init(remaining: Int) { self.remaining = remaining }
    }

    private var countdown: Countdown
    private let model: Model
    private let caption: String
    private let targetScreen: NSScreen?
    private let onFire: () -> Void
    private let onCancel: () -> Void
    private var windows: [NSWindow] = []
    private var ticker: Task<Void, Never>?
    private let escape = EscapeHotKey()

    init(seconds: Int, caption: String, targetScreen: NSScreen?, onFire: @escaping () -> Void, onCancel: @escaping () -> Void) {
        countdown = Countdown(seconds: seconds)
        model = Model(remaining: seconds)
        self.caption = caption
        self.targetScreen = targetScreen
        self.onFire = onFire
        self.onCancel = onCancel
    }

    func start() {
        guard countdown.state != .fire else { return onFire() }
        let target = targetScreen ?? NSScreen.main
        windows = NSScreen.screens.map { screen in
            makeWindow(for: screen, showsCounter: screen == target)
        }
        windows.forEach { $0.orderFrontRegardless() }
        escape.register { [weak self] in self?.cancel() }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                switch countdown.tick() {
                case let .counting(remaining): model.remaining = remaining
                case .fire: finish(fired: true); return
                case .cancelled: return
                }
            }
        }
    }

    func cancel() {
        guard countdown.cancel() == .cancelled else { return }
        finish(fired: false)
    }

    private func finish(fired: Bool) {
        ticker?.cancel()
        escape.unregister()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        fired ? onFire() : onCancel()
    }

    private func makeWindow(for screen: NSScreen, showsCounter: Bool) -> NSWindow {
        // Below the menu bar: the design leaves the menu bar undimmed.
        var frame = screen.frame
        frame.size.height = screen.visibleFrame.maxY - screen.frame.minY
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.level = .statusBar               // above app windows and the Dock, below open menus
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let root = CountdownView(model: model, caption: caption, showsCounter: showsCounter)
        window.contentView = NSHostingView(rootView: root)
        return window
    }
}

/// Capture-timer.png.
private struct CountdownView: View {
    let model: CountdownController.Model
    let caption: String
    let showsCounter: Bool

    var body: some View {
        ZStack {
            Color(CaptureStyle.countdownDim)
            if showsCounter {
                VStack(spacing: 16) {
                    Text("\(model.remaining)")
                        .font(.custom(CaptureStyle.Weight.semibold.rawValue, fixedSize: 84))
                        .tracking(-0.02 * 84)
                        .foregroundStyle(Color(CaptureStyle.text))
                        .frame(width: 168, height: 168)
                        .background(Circle().fill(Color(CaptureStyle.surface).opacity(CaptureStyle.panelOpacity)))
                        .overlay(Circle().strokeBorder(CaptureStyle.countdownBorder, lineWidth: 1))
                    Text("\(caption) \(model.remaining)")
                        .font(.custom(CaptureStyle.Weight.medium.rawValue, fixedSize: 15))
                        .foregroundStyle(Color(CaptureStyle.text))
                }
                VStack {
                    Spacer()
                    hint.padding(.bottom, CaptureStyle.toolbarBottom)
                }
            }
        }
        .ignoresSafeArea()
    }

    /// "Open the menu you want to capture [Esc] cancel".
    private var hint: some View {
        HStack(spacing: 10) {
            Text("Open the menu you want to capture")
            Text("Esc")
                .font(.custom(CaptureStyle.Weight.medium.rawValue, fixedSize: 12))
                .foregroundStyle(Color(CaptureStyle.text))
                .padding(.vertical, 2)
                .padding(.horizontal, 6)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(CaptureStyle.track)))
            Text("cancel")
        }
        .font(.custom(CaptureStyle.Weight.regular.rawValue, fixedSize: 13))
        .foregroundStyle(Color(CaptureStyle.secondary))
        .fixedSize()
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .modifier(PanelBackground(radius: 12))
    }
}

/// Escape as a system-wide hot key while the countdown runs. Kappe is not the active app then
/// (the user may be opening a menu), and a Carbon hot key needs no Accessibility permission.
@MainActor
final class EscapeHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static var action: (() -> Void)?

    func register(_ action: @escaping () -> Void) {
        unregister()
        Self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { EscapeHotKey.action?() }   // Carbon delivers on the main thread
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else {
            CaptureCoordinator.log.error("Countdown: could not install the Escape handler (\(status, privacy: .public))")
            return
        }
        let id = EventHotKeyID(signature: OSType(0x4B415050), id: 1)   // 'KAPP'
        let result = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &hotKey)
        if result != noErr {
            CaptureCoordinator.log.error("Countdown: Escape hot key unavailable (\(result, privacy: .public))")
        }
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        Self.action = nil
    }
}
