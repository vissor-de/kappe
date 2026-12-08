// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeShelf
import SwiftUI

/// The Shelf panel content (Shelf.png / Shelf-light.png): header, then tiles newest first.
struct ShelfView: View {
    let model: ShelfModel
    let controller: ShelfController

    /// Room for the 2 pt selection outline (offset 2) above the first and below the last tile.
    private let ringRoom: CGFloat = 4

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShelfLayout.radius, style: .continuous)
        VStack(spacing: 0) {
            header
                .padding(.horizontal, ShelfLayout.padding)
                .padding(.top, ShelfLayout.padding)
            if !model.items.isEmpty {
                ScrollView(.vertical) {
                    VStack(spacing: ShelfLayout.gap) {
                        ForEach(model.items) { capture in
                            ShelfTile(capture: capture, model: model, controller: controller)
                        }
                    }
                    .padding(.vertical, ringRoom)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.automatic)
                .padding(.top, ShelfLayout.gap - ringRoom)
                .padding(.bottom, ShelfLayout.padding - ringRoom)
            } else {
                Spacer(minLength: ShelfLayout.padding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(ShelfLayout.border)
        .background(shape.fill(ShelfStyle.panelFill))
        .overlay(shape.strokeBorder(ShelfStyle.panelBorder, lineWidth: ShelfLayout.border))
        .clipShape(shape)
        .contextMenu {
            Button("Clear Shelf") { controller.clear() }
            Button("Hide Shelf") { controller.hide() }
        }
    }

    /// Shelf.png: "Shelf", the count, Clear. (Hide Shelf is in the panel's context menu.)
    private var header: some View {
        HStack(spacing: 8) {
            Text("Shelf")
                .font(ShelfStyle.font("Geist-SemiBold", 13))
                .foregroundStyle(ShelfStyle.title)
            Text("\(model.items.count)")
                .font(ShelfStyle.font("Geist-Regular", 12))
                .foregroundStyle(ShelfStyle.count)
            Spacer(minLength: 0)
            Button { controller.clear() } label: {
                Text("Clear")
                    .font(ShelfStyle.font("Geist-Medium", 12))
                    .foregroundStyle(ShelfStyle.title)
                    .padding(.horizontal, 8)
                    .frame(height: ShelfLayout.headerHeight)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ShelfStyle.buttonFill))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.items.isEmpty)
        }
        .frame(height: ShelfLayout.headerHeight)
    }
}

/// One capture: thumbnail (the 206 pt content width at 16 : 10, radius 10), hover actions, caption.
struct ShelfTile: View {
    let capture: Capture
    let model: ShelfModel
    let controller: ShelfController
    @State private var hovering = false

    private var isSelected: Bool { model.selection.selected.contains(capture.id) }

    var body: some View {
        let size = ShelfLayout.tileSize
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: ShelfLayout.captionGap) {
            ZStack(alignment: .bottom) {
                thumbnail.frame(width: size.width, height: size.height)
                ShelfTileInteraction(
                    capture: capture, model: model, controller: controller,
                    thumbnail: model.thumbnails[capture.id], hovering: $hovering)
                if hovering { actionBar.padding(.bottom, 8) }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(ShelfStyle.ring, lineWidth: 2)
                        .padding(-3)   // outline 2 pt, offset 2 pt
                }
            }
            // Shelf-light.png: an Apple Intelligence title has an 11 pt sparkles icon in front, 5 apart.
            HStack(spacing: 5) {
                if capture.showsAITitle {
                    Icon("sparkles", size: 11, label: "Named by Apple Intelligence")
                }
                Text(ShelfTitle.fallback(for: capture))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(ShelfStyle.font("Geist-Medium", 11))
            .foregroundStyle(capture.showsAITitle ? ShelfStyle.aiCaption : ShelfStyle.caption)
            .frame(width: size.width, alignment: .leading)
        }
        .frame(width: size.width)
        // VoiceOver: one element per tile, its actions those of the hover bar. Activating it selects the
        // capture and gives the Shelf keyboard focus (ShelfKeyCommand).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(capture.starred ? "\(ShelfTitle.fallback(for: capture)), starred" : ShelfTitle.fallback(for: capture))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            model.selection.click(capture.id, modifier: .none, order: model.order)
            controller.takeKeyboardFocus()
        }
        .accessibilityAction(named: "Copy") { controller.copy(targets) }
        .accessibilityAction(named: "Copy for AI") { controller.copyForAI(targets) }
        .accessibilityAction(named: "Edit") { controller.edit(capture.id) }
        .accessibilityAction(named: "Pin") { PinController.shared.pin(targets) }
        .accessibilityAction(named: capture.starred ? "Unstar" : "Star") { controller.toggleStar(capture.id) }
        .accessibilityAction(named: "Delete") { controller.delete(targets) }
        .onAppear { model.loadThumbnail(for: capture) }
    }

    @ViewBuilder private var thumbnail: some View {
        if let image = model.thumbnails[capture.id] {
            Image(decorative: image, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ShelfStyle.placeholder
        }
    }

    /// Shelf.png: Copy, Copy for AI, Edit, Pin, Star, Delete.
    private var actionBar: some View {
        HStack(spacing: 2) {
            action("copy", "Copy") { controller.copy(targets) }
            action("sparkles", "Copy for AI") { controller.copyForAI(targets) }
            action("pencil", "Edit") { controller.edit(capture.id) }
            action("pin", "Pin") { PinController.shared.pin(targets) }
            action(capture.starred ? "star-filled" : "star", capture.starred ? "Unstar" : "Star") {
                controller.toggleStar(capture.id)
            }
            action("trash", "Delete") { controller.delete(targets) }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShelfStyle.actionBarFill))
    }

    private var targets: [UUID] { model.selection.targets(for: capture.id, order: model.order) }

    private func action(_ icon: String, _ label: String, enabled: Bool = true, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Icon(icon, size: 15)
                .foregroundStyle(enabled ? ShelfStyle.actionIcon : ShelfStyle.actionIconDisabled)
                .frame(width: 28, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
}
