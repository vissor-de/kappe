// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import SwiftUI

/// List view (Library-list-light.png): thumbnail, Name, App, Size, Captured, star; headers sort.
struct LibraryList: View {
    @Bindable var model: LibraryModel
    let controller: LibraryWindowController

    var body: some View {
        LazyVStack(spacing: Theme.Space.s4) {
            header
            ForEach(model.visible) { capture in
                LibraryListRow(model: model, controller: controller, capture: capture)
                    .id(capture.id)
            }
        }
    }

    private var header: some View {
        let c = LibraryStyle.listColumns
        return HStack(spacing: Theme.Space.s16) {
            Color.clear.frame(width: LibraryStyle.listThumb.width)
            headerButton("Name", .name).frame(maxWidth: .infinity, alignment: .leading)
            headerButton("App", .app).frame(width: c.app, alignment: .leading)
            headerButton("Size", .size).frame(width: c.size, alignment: .leading)
            headerButton("Captured", .captured).frame(width: c.captured, alignment: .leading)
            Color.clear.frame(width: c.star)
        }
        .padding(.horizontal, Theme.Space.s12)
        .frame(height: Theme.Control.height)
    }

    private func headerButton(_ title: String, _ column: ListSort.Column) -> some View {
        Button { model.sort.select(column) } label: {
            HStack(spacing: Theme.Space.s4) {
                Text(title)
                if model.sort.column == column {
                    Icon(model.sort.ascending ? "sort-ascending" : "sort-descending", size: 13)
                }
            }
            .font(.geist(.medium, 12))
            .foregroundStyle(Theme.ink2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LibraryListRow: View {
    let model: LibraryModel
    let controller: LibraryWindowController
    let capture: Capture
    @State private var hovering = false

    var body: some View {
        let selected = model.selection.selected.contains(capture.id)
        let c = LibraryStyle.listColumns
        HStack(spacing: Theme.Space.s16) {
            LibraryThumbnail(image: model.thumbnail(capture.id), radius: Theme.Radius.segment)
                .frame(width: LibraryStyle.listThumb.width, height: LibraryStyle.listThumb.height)
            Text(ShelfTitle.fallback(for: capture))
                .font(.geist(.medium, 13))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            cell(capture.sourceAppName ?? "", width: c.app)
            cell("\(capture.width) × \(capture.height)", width: c.size)
            cell(DayGrouping.stamp(capture.createdAt, now: Date(), calendar: .current), width: c.captured)
            Color.clear.frame(width: c.star, height: 1)
        }
        .padding(.horizontal, Theme.Space.s12)
        .frame(height: Theme.Control.listRowHeight)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            .fill(selected ? Theme.s2 : (hovering ? Theme.hov : .clear)))
        .overlay {
            LibraryItemInteraction(model: model, controller: controller, id: capture.id, onHover: { hovering = $0 }, dragFrame: { bounds in
                NSRect(x: Theme.Space.s12, y: (bounds.height - LibraryStyle.listThumb.height) / 2,
                       width: LibraryStyle.listThumb.width, height: LibraryStyle.listThumb.height)
            })
        }
        // VoiceOver: the row is one element (the star button stays its own); its actions are the context menu's.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowLabel)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.click(capture.id, modifier: .none) }
        .accessibilityAction(named: "Edit") { controller.edit(capture.id) }
        .accessibilityAction(named: "Copy") { controller.copy(controller.targets(for: capture.id)) }
        .accessibilityAction(named: "Copy for AI") { controller.copyForAI(controller.targets(for: capture.id)) }
        .accessibilityAction(named: "Keep as Text") { controller.keepAsText([capture.id]) }
        .accessibilityAction(named: "Add to Shelf") { controller.addToShelf(controller.targets(for: capture.id)) }
        .accessibilityAction(named: "Pin") { PinController.shared.pin(controller.targets(for: capture.id)) }
        .accessibilityAction(named: "Show in Finder") { controller.reveal(controller.targets(for: capture.id)) }
        .accessibilityAction(named: "Move to Trash") { controller.delete(controller.targets(for: capture.id)) }
        .overlay(alignment: .trailing) {
            // Above the click layer, so the star toggles without changing the selection.
            Button { controller.toggleStar([capture.id]) } label: {
                Icon(capture.starred ? "star-filled" : "star", size: 15)
                    .foregroundStyle(capture.starred ? Theme.ink : Theme.line)
                    .frame(width: c.star, height: Theme.Control.listRowHeight, alignment: .leading)   // design: start of its column
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, Theme.Space.s12)
            .accessibilityLabel(capture.starred ? "Unstar" : "Star")
        }
        .onAppear { model.loadThumbnail(for: capture) }
    }

    /// "Fennick, 11:05, Brannow, 2880 × 1800, starred".
    private var rowLabel: String {
        var parts = [ShelfTitle.fallback(for: capture)]
        if let app = capture.sourceAppName, !app.isEmpty { parts.append(app) }
        parts.append("\(capture.width) × \(capture.height)")
        parts.append(DayGrouping.stamp(capture.createdAt, now: Date(), calendar: .current))
        if capture.starred { parts.append("starred") }
        return parts.joined(separator: ", ")
    }

    private func cell(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(.geist(.regular, 13))
            .foregroundStyle(Theme.ink2)
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
    }
}
