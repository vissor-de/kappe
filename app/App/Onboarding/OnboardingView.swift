// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import SwiftUI

// Reference: design/screens/Onboarding-1..4-light.png / -dark.png (640 x 580 pt window).
// Measured at 2x: 40 pt side margins, illustration 48 pt from the top (under the traffic lights),
// 200 pt tall, 24 pt to the title, 8 pt to the body, footer 32 pt from the bottom.
enum OnboardingMetrics {
    static let windowSize = NSSize(width: 640, height: 580)   // design/tokens.json window.onboarding
    static let sideMargin: CGFloat = 40
    static let heroHeight: CGFloat = 200
    static let pageDot: CGFloat = 6
    static let activePageDotWidth: CGFloat = 18
    /// Onboarding-*.dc.html: hero radius 14, footer items 8 apart, cards 380 wide, rows 12 pt above and below.
    static let heroRadius: CGFloat = 14
    static let footerGap: CGFloat = 8
    static let cardWidth: CGFloat = 380
    static let rowPadding: CGFloat = 12
    /// 16 pt padding, lights row 12 pt: centres 22 pt from the top, the first light 20 pt from the left.
    static let trafficLights = WindowChrome.TrafficLights(inset: 20, centreY: 22)
}

struct OnboardingView: View {
    @State var page: Int
    let finish: () -> Void

    @Environment(Settings.self) private var settings
    @State private var permission = ScreenCapturePermission.shared
    @State private var launchAtLogin = LaunchAtLogin()

    static let pageCount = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
                .frame(maxWidth: .infinity)
                .frame(height: OnboardingMetrics.heroHeight)
                .background(
                    RoundedRectangle(cornerRadius: OnboardingMetrics.heroRadius, style: .continuous).fill(Theme.s1)
                )
                .padding(.top, Theme.Space.s48)

            // 22 / 28, 600, -0.01 em; body 13 / 19.
            Text(title)
                .font(.custom("Geist-SemiBold", fixedSize: 22))
                .lineSpacing(Theme.lineSpacing(28, size: 22, font: "Geist-SemiBold"))
                .tracking(-0.22)
                .foregroundStyle(Theme.ink)
                .padding(.top, Theme.Space.s24)
            Text(message)
                .font(.custom("Geist-Regular", fixedSize: 13))
                .lineSpacing(Theme.lineSpacing(19, size: 13))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.Space.s8)

            details
                .padding(.top, Theme.Space.s24)

            Spacer(minLength: 0)
            footer
                .padding(.bottom, Theme.Space.s32)
        }
        .padding(.horizontal, OnboardingMetrics.sideMargin)
        .frame(width: OnboardingMetrics.windowSize.width, height: OnboardingMetrics.windowSize.height)
        .background(Theme.win)
        .animation(.easeOut(duration: 0.15), value: page)
        .animation(.easeOut(duration: 0.15), value: permission.isGranted)
    }

    // MARK: Page content

    private var title: String {
        switch page {
        case 0: "Every screenshot, one place."
        case 1: "Allow screen capture"
        case 2: "Use the shortcuts you know"
        default: "You are set"
        }
    }

    private var message: String {
        switch page {
        case 0: "Kappe saves every capture to your Library, copies it to the clipboard and keeps it on the Shelf. No account, and nothing leaves your Mac."
        case 1: "macOS calls this Screen Recording. Kappe only takes still screenshots when you press a shortcut. Nothing is recorded, nothing leaves your Mac."
        case 2: "Switch off the macOS screenshot shortcuts once, and ⇧⌘3, ⇧⌘4 and ⇧⌘5 open Kappe instead. You can switch them back on in System Settings at any time."
        default: "Take your first screenshot with ⇧⌘4. It lands in your Library, on your clipboard and on the Shelf."
        }
    }

    @ViewBuilder
    private var hero: some View {
        switch page {
        case 0: AppIconImage(bodySize: 112)
        case 1: ScreenRecordingIllustration()
        case 2: ShortcutKeysIllustration()
        default: MenuBarIllustration()
        }
    }

    @ViewBuilder
    private var details: some View {
        @Bindable var settings = settings
        switch page {
        case 1:
            PermissionStatusLine(permission: permission)
                .pollsScreenCapturePermission()
        case 2:
            VStack(alignment: .leading, spacing: Theme.Space.s16) {
                SettingsCard {
                    SettingsToggleRow("Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Kappe", verticalPadding: OnboardingMetrics.rowPadding,
                                      minHeight: nil, isOn: $settings.useScreenshotKeys)
                }
                // Read-only check of macOS's own shortcuts (decision 10), every 2 s while this page shows.
                NativeShortcutStatusLine {
                    Button("Open Keyboard Shortcuts") {
                        SystemSettingsLink.open(SystemSettingsLink.keyboard)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                .pollsNativeShortcuts()
            }
        case 3:
            SettingsCard {
                SettingsToggleRow(
                    "Launch Kappe at login",
                    subtitle: launchAtLogin.errorMessage,
                    verticalPadding: OnboardingMetrics.rowPadding,
                    minHeight: nil,
                    isOn: Binding(get: { launchAtLogin.isEnabled }, set: { launchAtLogin.set($0) })
                )
                SettingsDivider()
                SettingsRow("Connect to Claude") {
                    Button {
                        SettingsWindowController.shared.show(tab: .claude)
                    } label: { IconLabel(title: "Set up", icon: "sparkles") }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .onAppear { launchAtLogin.refresh() }
        default:
            EmptyView()
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: OnboardingMetrics.footerGap) {
            PageDots(count: Self.pageCount, current: page)
            Spacer()
            if page > 0 {
                Button("Back") { page -= 1 }
                    .buttonStyle(PlainLinkButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            primaryButton
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch page {
        case 1 where !permission.isGranted:
            Button("Open System Settings") { permission.requestAndOpenSettings() }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        case Self.pageCount - 1:
            Button("Take a screenshot", action: finish)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        default:
            Button("Continue") { page += 1 }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// Page indicator: active page is an 18 x 6 pill in Primary, others 6 pt dots in Surface 2, 6 pt apart.
struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: OnboardingMetrics.pageDot) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Theme.acc : Theme.s2)
                    .frame(width: index == current ? OnboardingMetrics.activePageDotWidth : OnboardingMetrics.pageDot,
                           height: OnboardingMetrics.pageDot)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

/// Status line on page 2: waiting (orange), allowed (green), or relaunch needed.
struct PermissionStatusLine: View {
    let permission: ScreenCapturePermission

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            StatusDot(color: permission.isGranted ? Theme.statusOK : Theme.statusWaiting)
            Text(text)
                .font(.custom("Geist-Regular", fixedSize: 12))
                .lineSpacing(Theme.lineSpacing(17, size: 12))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if !permission.isGranted && permission.mayNeedRelaunch {
                Spacer(minLength: Theme.Space.s8)
                Button("Relaunch Kappe") {
                    permission.relaunch(resumeOnboardingPage: 2)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private var text: String {
        if permission.isGranted { return "Allowed. You are ready to capture." }
        if permission.mayNeedRelaunch { return "Already allowed Kappe? macOS applies it after a relaunch." }
        return "Waiting for permission. macOS may ask you to confirm it again from time to time."
    }
}

// MARK: - Illustrations

/// Page 2: a small copy of the System Settings list, Kappe switched on.
struct ScreenRecordingIllustration: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: 0) {
            Text("Screen & System Audio Recording")
                .font(.custom(TextStyle.headline.fontName, fixedSize: TextStyle.callout.size))
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.s16)
                .frame(height: 40)
            SettingsDivider()
            // Onboarding-2: another app's row, its icon a #2C2C2C tile in light and dark. The app is invented
            // ("Fennick", a neutral app-window glyph): sample content never names a real product.
            row(icon: AnyView(
                    RoundedRectangle(cornerRadius: Theme.Radius.segment, style: .continuous)
                        .fill(Color(.sRGB, red: 44 / 255, green: 44 / 255, blue: 44 / 255))
                        .frame(width: 24, height: 24)
                        .overlay { Icon("app-window", size: 14).foregroundStyle(Color.white.opacity(0.85)) }
                ),
                name: "Fennick", emphasized: false, isOn: false)
            SettingsDivider()
            row(icon: AnyView(AppIconImage(bodySize: 24)), name: "Kappe", emphasized: true, isOn: true)
        }
        .frame(width: OnboardingMetrics.cardWidth)
        .background(shape.fill(Theme.win))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func row(icon: AnyView, name: String, emphasized: Bool, isOn: Bool) -> some View {
        HStack(spacing: Theme.Space.s12) {
            icon
            Text(name)
                .font(.custom(emphasized ? TextStyle.headline.fontName : TextStyle.body.fontName,
                              fixedSize: TextStyle.body.size))
                .foregroundStyle(emphasized ? Theme.ink : Theme.ink2)
            Spacer()
            Toggle(name, isOn: .constant(isOn)).toggleStyle(KappeToggleStyle()).labelsHidden()
        }
        .padding(.horizontal, Theme.Space.s16)
        .padding(.vertical, 10)   // 24 pt icon: rows 44 pt
    }
}

/// Page 3: the three key caps: 44 pt high, 16 pt sides, radius 10, 18 / 600 with 0.04 em tracking, 12 apart.
struct ShortcutKeysIllustration: View {
    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            ForEach(["⇧⌘3", "⇧⌘4", "⇧⌘5"], id: \.self) { keys in
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                Text(keys)
                    .font(.custom("Geist-SemiBold", fixedSize: 18))
                    .tracking(0.04 * 18)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Theme.Space.s16)
                    .frame(height: 44)
                    .background(shape.fill(Theme.win))
                    .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Page 4 (Onboarding-4.dc.html): a 380 x 30 menu bar strip (12 pt sides, items 14 apart) with the Kappe
/// chip (26 x 20, radius 5, 15 pt symbol), Wi-Fi (15 pt) and the clock (12 pt); 10 pt below it the
/// "Kappe lives here" label (6 / 10 padding, 12 / 500), its right edge 120 pt in from the strip's.
struct MenuBarIllustration: View {
    private static let barSize = CGSize(width: 380, height: 30)
    private static let labelGap: CGFloat = 10
    private static let labelHeight: CGFloat = 28
    private static let labelRightInset: CGFloat = 120

    var body: some View {
        let bar = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        VStack(alignment: .trailing, spacing: Self.labelGap) {
            HStack(spacing: 14) {
                Spacer()
                Image("MenuBarIcon")
                    .renderingMode(.template)
                    .resizable()
                    .frame(width: 15, height: 15)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 26, height: 20)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.s2))
                Icon("wifi", size: 15).foregroundStyle(Theme.ink)
                Text(Date.now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                    .font(.custom("Geist-Regular", fixedSize: 12))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, Theme.Space.s12)
            .frame(width: Self.barSize.width, height: Self.barSize.height)
            .background(bar.fill(Theme.win))
            .overlay(bar.strokeBorder(Theme.line, lineWidth: 1))

            Text("Kappe lives here")
                .textStyle(.callout)
                .foregroundStyle(Theme.accInk)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: Self.labelHeight)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.acc))
                .padding(.trailing, Self.labelRightInset)
        }
        .frame(width: Self.barSize.width)
        .accessibilityHidden(true)
    }
}

/// Owns the onboarding window.
@MainActor
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()
    private var window: NSWindow?

    func show(page: Int = 0) {
        window?.close()
        let root = OnboardingView(page: min(max(page, 0), OnboardingView.pageCount - 1)) { [weak self] in
            self?.finish()
        }
        .environment(Settings.shared)

        let window = KappeWindow.make(
            id: "onboarding",
            title: "Welcome to Kappe",
            size: OnboardingMetrics.windowSize,
            miniaturizable: true,
            lights: OnboardingMetrics.trafficLights,
            rootView: root
        )
        self.window = window
        WindowPresenter.bringToFront(window, center: true)
    }

    /// "Take a screenshot": marks onboarding done and closes. Capture itself arrives in Phase 2.
    private func finish() {
        Settings.shared.onboardingCompleted = true
        window?.close()
        window = nil
    }
}
