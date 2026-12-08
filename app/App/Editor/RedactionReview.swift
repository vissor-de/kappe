// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeEditor
import KappeIntelligence
import KappeVision
import Observation
import OSLog
import SwiftUI

// Smart redaction in the editor.
// Banner: design/screens/Editor-light.png (project/Editor-light.dc.html, the role="status" bar above the image).
// Review: design/screens/Editor-redact-light.png, Editor-redact-dark.png (project/Editor-redact-light.dc.html).

/// The passes the editor runs: the rule-based one at once, then the Apple Intelligence one
/// (Settings › Intelligence › Smarter redaction, when Apple Intelligence is available) in the background.
@MainActor
enum RedactionPasses {
    static func rules() -> any RedactionPass { RuleBasedRedactionPass() }

    static func intelligence() -> (any RedactionPass)? {
        guard Settings.shared.smarterRedaction, IntelligenceService.shared.isAvailable else { return nil }
        return IntelligenceRedactionPass()
    }
}

/// Values from Editor-redact-light.dc.html, in screen points.
enum RedactionMetrics {
    /// #F43F72: the suggestion boxes and their labels.
    static let pink = PaletteColor.pink
    static let boxBorder: CGFloat = 2
    static let boxRadius: CGFloat = 4
    static let boxFillAlpha: CGFloat = 0.12
    static let dash: [CGFloat] = [6, 4]
    /// Labels: 11 pt semibold white, 2 × 7 pt padding, 5 pt corners, top 24 pt above the box.
    static let labelFont: CGFloat = 11
    static let labelPadding = CGSize(width: 7, height: 2)
    static let labelRadius: CGFloat = 5
    static let labelOffset: CGFloat = 24
    /// An unchecked suggestion is drawn at this opacity.
    static let uncheckedAlpha: CGFloat = 0.4
    /// "Email hidden" (Editor-light.png): #2C2C2E, #F7F4F2 text 11 pt medium, 4 × 8 pt padding, 6 pt corners,
    /// eye-off icon 12 pt 6 pt before the text, 12 pt from the area's left and 8 pt from its top.
    static let hiddenFill = NSColor(srgbRed: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255, alpha: 1)
    static let hiddenInk = NSColor(srgbRed: 0xF7 / 255, green: 0xF4 / 255, blue: 0xF2 / 255, alpha: 1)
    static let hiddenPadding = CGSize(width: 8, height: 4)
    static let hiddenRadius: CGFloat = 6
    static let hiddenIcon: CGFloat = 12
    static let hiddenGap: CGFloat = 6
    static let hiddenInset = CGSize(width: 12, height: 8)
}

/// One suggestion of the review: what the editor model needs, plus what the list shows.
struct RedactionItem: Identifiable, Equatable {
    let candidate: RedactionCandidate
    let kind: RedactionKind
    let text: String
    let source: RedactionSuggestion.Source

    var id: String { candidate.id }
}

/// Detection state and the review's choices for one editor session.
@MainActor
@Observable
final class RedactionReview {
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "redaction")
    private static let styleKey = "editor.redactionStyle"

    /// Everything found in this capture, dismissed or not.
    private(set) var items: [RedactionItem] = []
    /// The inspector shows the review (Editor-redact.png) instead of the object settings.
    var isReviewing = false
    /// Suggestions the user unticked in the list; the rest are hidden by "Hide N items".
    var unchecked: Set<String> = []
    /// Hide with: Pixelate is the design's selection. Remembered between captures.
    var style: RedactionStyle = RedactionStyle(rawValue: UserDefaults.standard.string(forKey: styleKey) ?? "") ?? .pixelate {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: Self.styleKey) }
    }

    private let model: EditorModel

    init(model: EditorModel) {
        self.model = model
    }

    /// Suggestions still open: not dismissed and not hidden by an object.
    var pending: [RedactionItem] {
        let open = Set(model.pendingRedactions(items.map(\.candidate)).map(\.id))
        return items.filter { open.contains($0.id) }
    }

    var checked: [RedactionItem] { pending.filter { !unchecked.contains($0.id) } }
    var showsReview: Bool { isReviewing && !pending.isEmpty && !model.isCropping && model.tool != .cutout }
    var showsBanner: Bool { !isReviewing && !pending.isEmpty && !model.isCropping && model.tool != .cutout }
    var usedIntelligence: Bool { pending.contains { $0.source == .intelligence } }

    /// Kinds in list order with their counts: "an email and a street address".
    var summary: String {
        let groups = Dictionary(grouping: pending, by: \.kind)
        return RedactionKind.summary(RedactionKind.allCases.compactMap { kind in groups[kind].map { (kind, $0.count) } })
    }

    // MARK: Detection

    /// Recognises the text of the original (or reads it from the OCR cache) and runs the rule-based pass, off
    /// the main thread; the Apple Intelligence pass follows (up to 20 s) and its suggestions are added when
    /// they arrive. Without that pass, a capture that was never edited and whose indexed text has nothing to
    /// find skips recognition; with it, only one with no indexed text does.
    func scan(id: UUID, original: CGImage, source: URL, edited: Bool, imageSize: CGSize) async {
        let cache = OCRCache.default
        let intelligence = RedactionPasses.intelligence()
        if !edited, cache.lines(id: id, source: source) == nil,
           let indexed = try? await AppServices.captureStore?.text(for: id) {
            let empty = indexed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if intelligence == nil ? SecretDetectors.detect(in: indexed).isEmpty : empty { return }
        }
        let image = UncheckedImage(image: original)
        let started = ContinuousClock.now
        let lines: [TextRecognizer.Line]
        do {
            lines = try await Task.detached(priority: .utility) {
                try cache.lines(id: id, source: source, image: image.image)
            }.value
        } catch {
            Self.log.error("Smart redaction failed: \(error.logSummary, privacy: .public)")
            return
        }
        var found = await RedactionScanner(passes: [RedactionPasses.rules()]).scan(lines)
        show(found, imageSize: imageSize)
        Self.log.notice("Smart redaction: \(self.items.count, privacy: .public) suggestion(s) in \(CaptureCoordinator.ms(ContinuousClock.now - started), privacy: .public) ms")

        guard let intelligence, !lines.isEmpty, !Task.isCancelled else { return }
        let aiStarted = ContinuousClock.now
        do {
            let added = try await intelligence.suggestions(for: lines)
            guard !Task.isCancelled else { return }
            found = RedactionScanner.merge(found, added)
            show(found, imageSize: imageSize)
            Self.log.notice("Smarter redaction: \(added.count, privacy: .public) span(s) in \(CaptureCoordinator.ms(ContinuousClock.now - aiStarted), privacy: .public) ms")
        } catch {
            Self.log.error("Smarter redaction failed: \(error.logSummary, privacy: .public)")
        }
    }

    /// Replaces the items; the user's unticked choices stay (they are kept by id).
    private func show(_ found: [RedactionSuggestion], imageSize: CGSize) {
        items = found.map { suggestion in
            RedactionItem(candidate: RedactionCandidate(id: suggestion.id, label: suggestion.kind.label,
                                                        rects: suggestion.rects(in: imageSize)),
                          kind: suggestion.kind, text: suggestion.text, source: suggestion.source)
        }.filter { !$0.candidate.rects.isEmpty }
    }

    // MARK: Actions (each one undo step)

    func review() {
        unchecked = []
        isReviewing = true
        model.selection = []
        model.tool = .blur   // Editor-redact.png shows Blur selected in the rail.
    }

    func endReview() { isReviewing = false }

    /// The banner's Hide all.
    func hideAll() {
        model.resolveRedactions(accept: pending.map(\.candidate), style: style)
        endReview()
    }

    /// Hide N items: the ticked ones are hidden, the unticked ones dismissed.
    func hideChecked() {
        let open = pending
        model.resolveRedactions(accept: open.filter { !unchecked.contains($0.id) }.map(\.candidate), style: style,
                                dismiss: open.filter { unchecked.contains($0.id) }.map(\.id))
        endReview()
    }

    /// Skip: every open suggestion dismissed for this capture.
    func skip() {
        model.dismissRedactions(pending.map(\.id))
        endReview()
    }

    func hide(_ item: RedactionItem) {
        model.resolveRedactions(accept: [item.candidate], style: style)
    }

    func dismiss(_ item: RedactionItem) {
        model.dismissRedactions([item.id])
    }

    func toggle(_ id: String) {
        if unchecked.contains(id) { unchecked.remove(id) } else { unchecked.insert(id) }
    }

    func setChecked(_ ids: [String], _ on: Bool) {
        if on { unchecked.subtract(ids) } else { unchecked.formUnion(ids) }
    }

    /// The open suggestion under `point` (image points), for clicks on the canvas during the review.
    func item(at point: CGPoint) -> RedactionItem? {
        pending.last { $0.candidate.rects.contains { $0.contains(point) } }
    }
}

private struct UncheckedImage: @unchecked Sendable {
    let image: CGImage
}

// MARK: - Canvas drawing

/// Draws the review's suggestion boxes and the "Email hidden" labels on the editor canvas (never exported).
/// The context is the canvas view's (flipped, image points); `s` is points per screen point.
@MainActor
enum RedactionCanvas {
    static func drawSuggestions(_ review: RedactionReview, origin: CGPoint, scale s: CGFloat, in ctx: CGContext) {
        guard review.showsReview else { return }
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        let pink = RedactionMetrics.pink
        for item in review.pending {
            let alpha: CGFloat = review.unchecked.contains(item.id) ? RedactionMetrics.uncheckedAlpha : 1
            let radius = RedactionMetrics.boxRadius * s
            for rect in item.candidate.rects {
                let inner = rect.insetBy(dx: RedactionMetrics.boxBorder * s / 2, dy: RedactionMetrics.boxBorder * s / 2)
                let path = CGPath(roundedRect: inner, cornerWidth: min(radius, inner.width / 2), cornerHeight: min(radius, inner.height / 2),
                                  transform: nil)
                ctx.setFillColor(pink.cgColor(alpha: RedactionMetrics.boxFillAlpha * alpha))
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(pink.cgColor(alpha: alpha))
                ctx.setLineWidth(RedactionMetrics.boxBorder * s)
                ctx.setLineDash(phase: 0, lengths: RedactionMetrics.dash.map { $0 * s })
                ctx.addPath(path)
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            if let first = item.candidate.rects.first {
                drawSuggestionLabel(item, above: first, scale: s, alpha: alpha)
            }
        }
        ctx.restoreGState()
    }

    /// The pink label 24 pt above the box (inside it, at the top, when the image ends there).
    private static func drawSuggestionLabel(_ item: RedactionItem, above rect: CGRect, scale s: CGFloat, alpha: CGFloat) {
        let font = NSFont(name: "Geist-SemiBold", size: RedactionMetrics.labelFont * s) ?? .systemFont(ofSize: RedactionMetrics.labelFont * s, weight: .semibold)
        let text = NSAttributedString(string: item.kind.label, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
        let icon: CGFloat = item.source == .intelligence ? 10 * s : 0
        let gap: CGFloat = icon > 0 ? 4 * s : 0
        let size = text.size()
        let pad = RedactionMetrics.labelPadding
        let width = size.width + icon + gap + pad.width * 2 * s, height = size.height + pad.height * 2 * s
        var y = rect.minY - RedactionMetrics.labelOffset * s
        if y < 0 { y = rect.minY + 4 * s }
        let chip = CGRect(x: rect.minX, y: y, width: width, height: height)
        NSColor(cgColor: RedactionMetrics.pink.cgColor(alpha: alpha))?.setFill()
        NSBezierPath(roundedRect: chip, xRadius: RedactionMetrics.labelRadius * s, yRadius: RedactionMetrics.labelRadius * s).fill()
        var x = chip.minX + pad.width * s
        if icon > 0 {
            drawIcon("sparkles", in: CGRect(x: x, y: chip.midY - icon / 2, width: icon, height: icon), color: NSColor.white.withAlphaComponent(alpha))
            x += icon + gap
        }
        text.draw(at: CGPoint(x: x, y: chip.minY + pad.height * s))
    }

    /// "Email hidden" on objects that hide a suggestion: inside the area when it fits, else above it while selected.
    static func drawHiddenLabels(_ document: EditDocument, selection: Set<UUID>, origin: CGPoint, scale s: CGFloat, in ctx: CGContext) {
        let labelled = document.annotations.filter { $0.redactionLabel != nil && $0.kind.isEffect }
        guard !labelled.isEmpty else { return }
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        let font = NSFont(name: "Geist-Medium", size: RedactionMetrics.labelFont * s) ?? .systemFont(ofSize: RedactionMetrics.labelFont * s, weight: .medium)
        let pad = RedactionMetrics.hiddenPadding, inset = RedactionMetrics.hiddenInset
        for annotation in labelled {
            let text = NSAttributedString(string: "\(annotation.redactionLabel ?? "") hidden",
                                          attributes: [.font: font, .foregroundColor: RedactionMetrics.hiddenInk])
            let size = text.size()
            let icon = RedactionMetrics.hiddenIcon * s, gap = RedactionMetrics.hiddenGap * s
            let width = pad.width * 2 * s + icon + gap + size.width, height = pad.height * 2 * s + max(size.height, icon)
            let area = annotation.rect
            var chip = CGRect(x: area.minX + inset.width * s, y: area.minY + inset.height * s, width: width, height: height)
            if chip.maxX > area.maxX || chip.maxY > area.maxY {
                guard selection.contains(annotation.id) else { continue }
                chip.origin = CGPoint(x: area.minX, y: max(-origin.y, area.minY - height - 6 * s))
            }
            RedactionMetrics.hiddenFill.setFill()
            NSBezierPath(roundedRect: chip, xRadius: RedactionMetrics.hiddenRadius * s, yRadius: RedactionMetrics.hiddenRadius * s).fill()
            drawIcon("eye-off", in: CGRect(x: chip.minX + pad.width * s, y: chip.midY - icon / 2, width: icon, height: icon),
                     color: RedactionMetrics.hiddenInk)
            text.draw(at: CGPoint(x: chip.minX + pad.width * s + icon + gap, y: chip.midY - size.height / 2))
        }
        ctx.restoreGState()
    }

    /// A template icon from Assets.xcassets/Icons in `color`.
    private static func drawIcon(_ name: String, in rect: CGRect, color: NSColor) {
        guard let image = NSImage(named: "Icons/\(name)") else { return }
        let tinted = NSImage(size: rect.size, flipped: false) { bounds in
            image.draw(in: bounds)
            color.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

// MARK: - Banner

/// Editor-light.png's status bar above the image: shield icon, "2 private items found:" and what they are,
/// Review and Hide all.
struct RedactionBanner: View {
    let review: RedactionReview

    var body: some View {
        let count = review.pending.count
        HStack(spacing: 12) {
            Icon("shield-check", size: 18)
                .foregroundStyle(Theme.ink)
            (Text("\(count) private \(count == 1 ? "item" : "items") found:")
                .font(.custom("Geist-SemiBold", fixedSize: 13))
                .foregroundColor(Theme.ink)
                + Text(" " + review.summary)
                .font(.custom("Geist-Regular", fixedSize: 13))
                .foregroundColor(Theme.ink2))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Button("Review") { review.review() }
                .buttonStyle(EditorGhostButtonStyle())
            Button { review.hideAll() } label: { IconLabel(title: "Hide all", icon: "eye-off") }
                .buttonStyle(EditorSecondaryButtonStyle())
                .help("Hide every item with \(review.style.title.lowercased())")
        }
        .padding(.leading, 14)
        .padding([.trailing, .vertical], 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.win))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: - Review inspector

/// Editor-redact.png's inspector: "3 private items", the list with check boxes, Hide with, Skip and Hide N items.
struct RedactionInspector: View {
    let review: RedactionReview

    var body: some View {
        let pending = review.pending
        let checked = review.checked.count
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(pending.count) private \(pending.count == 1 ? "item" : "items")")
                    .font(.custom("Geist-SemiBold", fixedSize: 15))
                    .foregroundStyle(Theme.ink)
                    .frame(height: 20)
                Text("Pick what to hide before you share.")
                    .font(.custom("Geist-Regular", fixedSize: 12))
                    .foregroundStyle(Theme.ink2)
                    .frame(minHeight: 17)
            }
            ViewThatFits(in: .vertical) {
                list(pending)
                ScrollView { list(pending) }.scrollIndicators(.automatic)
            }
            InspectorGroup("Hide with") {
                InspectorSegmented(options: RedactionStyle.allCases.map { ($0, $0.title) }, selection: review.style) {
                    review.style = $0
                }
            }
            if review.usedIntelligence {
                HStack(spacing: 8) {
                    Icon("sparkles", size: 12)
                    Text("Names and addresses found by Apple Intelligence")
                        .font(.custom("Geist-Regular", fixedSize: 12))
                }
                .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Skip") { review.skip() }
                    .buttonStyle(EditorSecondaryButtonStyle())
                    .help("Dismiss every item for this capture")
                Button { review.hideChecked() } label: {
                    IconLabel(title: "Hide \(checked) \(checked == 1 ? "item" : "items")", icon: "eye-off")
                }
                .buttonStyle(EditorPrimaryButtonStyle())
                .disabled(checked == 0)
                .help("Hide the ticked items (Return). Escape closes the review.")
            }
        }
    }

    /// Rows grouped by kind; a kind with more than one item gets a row that ticks them all, with the count.
    private func list(_ pending: [RedactionItem]) -> some View {
        let groups = RedactionKind.allCases.compactMap { kind -> (RedactionKind, [RedactionItem])? in
            let items = pending.filter { $0.kind == kind }
            return items.isEmpty ? nil : (kind, items)
        }
        var rows: [RedactionRow.Content] = []
        for (kind, items) in groups {
            if items.count > 1 { rows.append(.group(kind, items)) }
            rows.append(contentsOf: items.map { RedactionRow.Content.item($0) })
        }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, content in
                RedactionRow(review: review, content: content)
                if index < rows.count - 1 { Rectangle().fill(Theme.line).frame(height: 1) }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// One row: an 18 pt check box (5 pt corners, Ink fill and a white check when ticked), the kind (13 pt medium)
/// and what was found (12 pt Ink 2, one line). Hovering an item row shows Hide and Dismiss for that item.
private struct RedactionRow: View {
    enum Content {
        case group(RedactionKind, [RedactionItem])
        case item(RedactionItem)

        var id: String {
            switch self {
            case let .group(kind, _): "group-" + kind.rawValue
            case let .item(item): item.id
            }
        }
    }

    let review: RedactionReview
    let content: Content
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CheckBox(state: state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.custom("Geist-Medium", fixedSize: 13))
                        .foregroundStyle(Theme.ink)
                    if case let .item(item) = content, item.source == .intelligence {
                        Icon("sparkles", size: 12, label: "Found by Apple Intelligence").foregroundStyle(Theme.ink2)
                    }
                }
                if case let .item(item) = content {
                    Text(item.text)
                        .font(.custom("Geist-Regular", fixedSize: 12))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hovering, case let .item(item) = content {
                HStack(spacing: 2) {
                    rowButton("eye-off", "Hide this item") { review.hide(item) }
                    rowButton("x", "Dismiss this item") { review.dismiss(item) }
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onTapGesture { tap() }
        .onHover { hovering = $0 }
        .contextMenu {
            if case let .item(item) = content {
                Button("Hide") { review.hide(item) }
                Button("Dismiss") { review.dismiss(item) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(state == .on ? "Will be hidden" : state == .mixed ? "Some will be hidden" : "Will not be hidden")
    }

    private var title: String {
        switch content {
        case let .group(kind, items): kind.phrase(count: items.count).prefix(1).uppercased() + kind.phrase(count: items.count).dropFirst()
        case let .item(item): item.kind.title
        }
    }

    private var state: CheckBox.State {
        switch content {
        case let .group(_, items):
            let on = items.filter { !review.unchecked.contains($0.id) }.count
            return on == items.count ? .on : on == 0 ? .off : .mixed
        case let .item(item):
            return review.unchecked.contains(item.id) ? .off : .on
        }
    }

    private func tap() {
        switch content {
        case let .group(_, items): review.setChecked(items.map(\.id), state != .on)
        case let .item(item): review.toggle(item.id)
        }
    }

    private func rowButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(icon, size: 14)
                .foregroundStyle(Theme.ink2)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct CheckBox: View {
    enum State { case on, off, mixed }
    let state: State

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            if state == .off {
                shape.fill(Theme.win)
                shape.strokeBorder(Theme.ink3, lineWidth: 1.5)
            } else {
                shape.fill(Theme.acc)
                if state == .on {
                    Icon("check-heavy", size: 12).foregroundStyle(Theme.accInk)
                } else {
                    Rectangle().fill(Theme.accInk).frame(width: 8, height: 2)
                }
            }
        }
        .frame(width: 18, height: 18)
    }
}
