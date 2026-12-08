// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import SwiftUI

/// Settings tabs, in the order of design/screens/Settings-*.png.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, shortcuts, library, intelligence, claude, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .library: "Library"
        case .intelligence: "Intelligence"
        case .claude: "Claude"
        case .about: "About"
        }
    }

    var icon: String {
        switch self {
        case .general: "adjustments-horizontal"
        case .shortcuts: "keyboard"
        case .library: "photo"
        case .intelligence: "sparkles"
        case .claude: "plug-connected"
        case .about: "info-circle"
        }
    }
}

/// The Settings window content: own header (title + tab bar) over the selected tab.
/// Reports its size so the window follows each tab's height.
struct SettingsView: View {
    @Bindable var selection: SettingsSelection
    var onSizeChange: (CGSize) -> Void = { _ in }
    var onTabChange: (SettingsTab) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            SettingsHeader(selection: $selection.tab)
            Rectangle().fill(Theme.line).frame(height: 1)
            page
        }
        .frame(width: SettingsWindow.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange($0) }
        .onChange(of: selection.tab, initial: true) { _, tab in onTabChange(tab) }
    }

    @ViewBuilder
    private var page: some View {
        switch selection.tab {
        case .general: GeneralSettingsTab()
        case .shortcuts: ShortcutsSettingsTab()
        case .library: LibrarySettingsTab()
        case .intelligence: IntelligenceSettingsTab()
        case .claude: ClaudeSettingsTab()
        case .about: AboutSettingsTab()
        }
    }
}

/// Header from the designs: centred window title, then the tab bar, on the Window colour.
/// Settings-*-light.dc.html: 16 pt top padding, a 16 pt row with the traffic lights and the centred
/// 13 / 600 title (centre 24 pt from the top), 12 pt, tabs 88 x 56 4 pt apart, 16 pt to the Line border.
struct SettingsHeader: View {
    @Binding var selection: SettingsTab

    var body: some View {
        VStack(spacing: 0) {
            Text(selection.title)
                .font(.custom(TextStyle.headline.fontName, fixedSize: TextStyle.body.size))
                .foregroundStyle(Theme.ink)
                .frame(height: SettingsHeaderMetrics.titleRow)
                .padding(.top, SettingsHeaderMetrics.top)
                .padding(.bottom, 12)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: Theme.Space.s4) {
                ForEach(SettingsTab.allCases) { tab in
                    SettingsTabButton(tab: tab, isSelected: tab == selection) { selection = tab }
                }
            }
            .padding(.bottom, Theme.Space.s16)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.win)
    }
}

struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: Theme.Space.s4) {
                Icon(tab.icon, size: SettingsHeaderMetrics.iconSize)
                Text(tab.title)
                    .font(.custom(isSelected ? TextStyle.headline.fontName : TextStyle.callout.fontName,
                                  fixedSize: TextStyle.callout.size))
                    .frame(height: TextStyle.callout.lineHeight)
            }
            .foregroundStyle(isSelected ? Theme.ink : Theme.ink2)
            .padding(.vertical, Theme.Space.s8)
            .frame(width: SettingsHeaderMetrics.tabWidth)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(isSelected ? Theme.s2 : (isHovered ? Theme.hov : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

enum SettingsHeaderMetrics {
    /// Measured from the designs (tab pill 176 px wide at 2x, icon glyph 32 px).
    static let tabWidth: CGFloat = 88
    static let iconSize: CGFloat = 20
    static let top: CGFloat = 16
    static let titleRow: CGFloat = 16
    /// The traffic lights in the title row: 20 pt from the left edge, centred on the title.
    static let trafficLights = WindowChrome.TrafficLights(inset: 20, centreY: top + titleRow / 2)
}

/// The selected Settings tab, kept by the window controller so it can open a given tab.
@MainActor @Observable
final class SettingsSelection {
    var tab: SettingsTab = .general
}

/// Owns the Settings window (an NSWindow, so the header and tab bar can follow the design).
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let selection = SettingsSelection()

    /// Shows Settings; with `tab`, on that tab (onboarding's "Connect to Claude › Set up" opens Claude).
    func show(tab: SettingsTab? = nil) {
        if let tab { selection.tab = tab }
        if let window {
            WindowPresenter.bringToFront(window, center: false)
            return
        }
        let root = SettingsView(
            selection: selection,
            onSizeChange: { [weak self] size in self?.resize(to: size) },
            onTabChange: { [weak self] tab in self?.window?.title = tab.title }
        )
        .environment(Settings.shared)
        .environment(\.captureStore, AppServices.captureStore)

        let window = KappeWindow.make(
            id: "settings",
            title: SettingsTab.general.title,
            size: NSSize(width: SettingsWindow.width, height: 600),
            miniaturizable: true,
            lights: SettingsHeaderMetrics.trafficLights,
            rootView: root
        )
        self.window = window
        WindowPresenter.bringToFront(window, center: true)
    }

    /// Keeps the top edge in place, like native Settings windows.
    private func resize(to size: CGSize) {
        guard let window, size.height > 0 else { return }
        // Full-size content view: the window frame is the content's size (see KappeWindow.make).
        var frame = NSRect(origin: .zero, size: NSSize(width: SettingsWindow.width, height: ceil(size.height)))
        frame.origin.x = window.frame.minX
        frame.origin.y = window.frame.maxY - frame.height
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true, animate: window.isVisible)
    }
}
