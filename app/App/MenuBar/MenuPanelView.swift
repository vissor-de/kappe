// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShelf
import SwiftUI

/// One row of the menu panel.
struct MenuEntry: Identifiable {
    enum Accessory { case shortcut(String), chevron, none }

    let id: String
    let title: String
    let icon: String
    var accessory: Accessory = .none
    var enabled = true
    let action: @MainActor () -> Void
}

/// Hover and keyboard highlight.
@MainActor
@Observable
final class MenuPanelModel {
    var highlighted: String?
    @ObservationIgnored var entries: [MenuEntry] = []
    /// Ids that arrows walk through, in order (enabled rows plus the On Shelf header).
    @ObservationIgnored var navigable: [String] = []
}

/// Menu-light.png / Menu-dark.png: 312 wide, padding 6, radius 14, rows 30 high with 2 pt gaps.
struct MenuPanelView: View {
    let model: MenuPanelModel
    let shelf: ShelfModel
    let controller: MenuPanelController

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 2) {
            header
            ForEach(section(0)) { row($0) }
            divider
            sectionLabel("Tools")
            ForEach(section(1)) { row($0) }
            divider
            shelfHeader
            shelfThumbnails
            divider
            ForEach(section(2)) { row($0) }
        }
        .padding(MenuPanelMetrics.panelInset - 1)
        .padding(1)
        .frame(width: MenuPanelMetrics.panelWidth)
        .background(shape.fill(MenuStyle.fill))
        .overlay(shape.strokeBorder(MenuStyle.line, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func section(_ index: Int) -> [MenuEntry] {
        controller.sections[index]
    }

    /// Symbol, "Kappe", and the Settings button.
    private var header: some View {
        HStack(spacing: 10) {
            Image("Symbol").resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            Text("Kappe")
                .font(.custom("Geist-SemiBold", fixedSize: 13))
                .foregroundStyle(MenuStyle.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { controller.run { SettingsWindowController.shared.show() } } label: {
                Icon("adjustments-horizontal", size: 16)
                    .foregroundStyle(MenuStyle.ink)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(model.highlighted == "header.settings" ? MenuStyle.hover : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { if $0 { model.highlighted = "header.settings" } }
            .accessibilityLabel("Settings")
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 6))
    }

    private func row(_ entry: MenuEntry) -> some View {
        let highlighted = entry.enabled && model.highlighted == entry.id
        return Button { controller.activate(entry.id) } label: {
            HStack(spacing: MenuPanelMetrics.gap) {
                Icon(entry.icon, size: MenuPanelMetrics.iconSize).foregroundStyle(entry.enabled ? MenuStyle.ink2 : MenuStyle.ink3)
                // Never truncated; LabelFitTests checks every title fits next to the longest shortcut.
                Text(entry.title)
                    .font(.custom(MenuPanelMetrics.titleFont, fixedSize: MenuPanelMetrics.titleSize))
                    .foregroundStyle(entry.enabled ? MenuStyle.ink : MenuStyle.ink3)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch entry.accessory {
                case let .shortcut(keys):
                    Text(keys)
                        .font(.custom(MenuPanelMetrics.shortcutFont, fixedSize: MenuPanelMetrics.shortcutSize))
                        .tracking(MenuPanelMetrics.shortcutTracking)
                        .foregroundStyle(entry.enabled ? MenuStyle.ink2 : MenuStyle.ink3)
                        .lineLimit(1)
                        .fixedSize()
                case .chevron:
                    Icon("chevron-right", size: MenuPanelMetrics.chevronSize).foregroundStyle(MenuStyle.ink2)
                case .none:
                    EmptyView()
                }
            }
            .padding(.horizontal, MenuPanelMetrics.rowPadding)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(highlighted ? MenuStyle.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!entry.enabled)
        .onHover { inside in
            if inside, entry.enabled { model.highlighted = entry.id }
        }
    }

    private var divider: some View {
        Rectangle().fill(MenuStyle.line).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.custom("Geist-SemiBold", fixedSize: 12))
            .foregroundStyle(MenuStyle.ink2)
            .padding(EdgeInsets(top: 6, leading: 10, bottom: 4, trailing: 10))
    }

    /// "On Shelf" and the count. Clicking it (or Return) shows the Shelf.
    private var shelfHeader: some View {
        Button { controller.activate(MenuPanelController.shelfID) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text("On Shelf").font(.custom("Geist-SemiBold", fixedSize: 12))
                Spacer(minLength: 0)
                Text("\(shelf.items.count)").font(.custom("Geist-Regular", fixedSize: 12))
            }
            .foregroundStyle(MenuStyle.ink2)
            .padding(EdgeInsets(top: 6, leading: 10, bottom: 4, trailing: 10))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(model.highlighted == MenuPanelController.shelfID ? MenuStyle.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { model.highlighted = MenuPanelController.shelfID } }
        .help("Show Shelf")
    }

    /// The four newest Shelf captures, 44 high, radius 6, 6 apart. Click copies, drag drags out.
    private var shelfThumbnails: some View {
        let items = Array(shelf.items.prefix(MenuPanelController.shelfThumbnailCount))
        return HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { index in
                if index < items.count {
                    MenuThumbnail(capture: items[index], shelf: shelf, controller: controller)
                } else {
                    Color.clear.frame(maxWidth: .infinity).frame(height: 44)
                }
            }
        }
        .padding(EdgeInsets(top: 4, leading: 10, bottom: 8, trailing: 10))
    }
}

private struct MenuThumbnail: View {
    let capture: Capture
    let shelf: ShelfModel
    let controller: MenuPanelController

    var body: some View {
        ZStack {
            if let image = shelf.thumbnails[capture.id] {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else {
                MenuStyle.placeholder
            }
            MenuThumbnailInteraction(fileURL: shelf.fileURL(for: capture), thumbnail: shelf.thumbnails[capture.id]) {
                controller.run { ShelfController.shared.copy([capture.id]) }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(ShelfTitle.fallback(for: capture))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShelfTitle.fallback(for: capture))
        .accessibilityHint("Copies the capture")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { controller.run { ShelfController.shared.copy([capture.id]) } }
        .onAppear { shelf.loadThumbnail(for: capture) }
    }
}

/// Click copies; a drag provides the file URL and PNG data, as a Shelf tile does.
private struct MenuThumbnailInteraction: NSViewRepresentable {
    let fileURL: URL
    let thumbnail: CGImage?
    let onClick: () -> Void

    func makeNSView(context: Context) -> View {
        let view = View()
        update(view)
        return view
    }

    func updateNSView(_ view: View, context: Context) { update(view) }

    private func update(_ view: View) {
        view.fileURL = fileURL
        view.thumbnail = thumbnail
        view.onClick = onClick
    }

    final class View: NSView, NSDraggingSource {
        var fileURL: URL?
        var thumbnail: CGImage?
        var onClick: () -> Void = {}
        private var downPoint: NSPoint?
        private var dragged = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            downPoint = event.locationInWindow
            dragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard !dragged, let start = downPoint, let fileURL,
                  hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3,
                  let item = ShelfPasteboard.item(for: fileURL) else { return }
            dragged = true
            let dragItem = NSDraggingItem(pasteboardWriter: item)
            let image = thumbnail.map { NSImage(cgImage: $0, size: bounds.size) } ?? NSImage(size: bounds.size)
            dragItem.setDraggingFrame(bounds, contents: image)
            beginDraggingSession(with: [dragItem], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            if !dragged, downPoint != nil { onClick() }
            downPoint = nil
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .generic] : []
        }
    }
}

/// Colours of the menu panel: tokens line, hov, ink, ink2, ink3; fill from the designs.
enum MenuStyle {
    static let fill = dynamic(light: (0xFFFFFF, 0.97), dark: (0x141414, 0.96))
    static let line = dynamic(light: (0xE6E1DF, 1), dark: (0x3A3A3C, 1))
    static let hover = dynamic(light: (0xF1EEED, 1), dark: (0x323234, 1))
    static let ink = dynamic(light: (0x0B0B0B, 1), dark: (0xF5F5F7, 1))
    static let ink2 = dynamic(light: (0x5E595C, 1), dark: (0xAEAEB2, 1))
    /// Disabled rows (later phases): ink3, as disabled controls elsewhere.
    static let ink3 = dynamic(light: (0x736E71, 1), dark: (0x8E8E93, 1))
    static let placeholder = dynamic(light: (0xF4F1F0, 1), dark: (0x2C2C2E, 1))

    private static func dynamic(light: (UInt32, CGFloat), dark: (UInt32, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (hex, alpha) = isDark ? dark : light
            return NSColor(hex: hex).withAlphaComponent(alpha)
        })
    }
}
