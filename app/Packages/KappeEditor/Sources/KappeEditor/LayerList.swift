// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The Layers panel's rows (Cutout-layers-light.png), top to bottom = front to back: the objects in front of
/// the lifted subject (frontmost first), the subject, the objects behind it, the background. Blur, pixelate
/// and solid areas are not listed: they belong to the pixels.
public struct LayerRow: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case object(UUID, Annotation.Kind)
        case subject
        case background
    }

    public var kind: Kind
    public var name: String
    public var detail: String
    public var hidden: Bool

    public var id: Kind { kind }
}

public enum LayerList {
    /// Empty without a lift.
    public static func rows(_ document: EditDocument) -> [LayerRow] {
        guard let lift = document.lift else { return [] }
        let behind = document.behindCount
        let objects = document.annotations.enumerated().filter { !$0.element.kind.isEffect }
        let front = objects.filter { $0.offset >= behind }.reversed().map { row($0.element) }
        let back = objects.filter { $0.offset < behind }.reversed().map { row($0.element) }
        let size = lift.placedPixelSize
        let subject = LayerRow(kind: .subject, name: "Subject", detail: "\(size.width) × \(size.height)", hidden: lift.subjectHidden)
        let background = LayerRow(kind: .background, name: "Background", detail: backgroundName(lift.background),
                                  hidden: lift.backgroundHidden)
        return front + [subject] + back + [background]
    }

    static func row(_ a: Annotation) -> LayerRow {
        LayerRow(kind: .object(a.id, a.kind), name: name(a), detail: detail(a), hidden: a.hidden)
    }

    /// Text: its first line (the panel truncates it); others: the tool's name, steps with their number.
    public static func name(_ a: Annotation) -> String {
        switch a.kind {
        case .text:
            let line = (a.text ?? "").split(whereSeparator: \.isNewline).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            return line.isEmpty ? "Text" : line
        case .step: return "Step \(a.number ?? 1)"
        default: return title(a.kind)
        }
    }

    /// Under the name: "Text" for a label (its name is its text), otherwise the object's colour.
    public static func detail(_ a: Annotation) -> String {
        a.kind == .text ? "Text" : a.color.name
    }

    public static func title(_ kind: Annotation.Kind) -> String {
        switch kind {
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .highlighter: "Highlight"
        case .step: "Step"
        case .blur: "Blur"
        case .pixelate: "Pixelate"
        case .solid: "Solid"
        }
    }

    public static func backgroundName(_ background: LiftBackground) -> String {
        switch background {
        case .original: "Original"
        case .blur: "Blurred"
        case .colour(let colour): colour?.name ?? "None"
        }
    }
}

extension PaletteColor {
    /// The colour's name, for the Layers panel.
    public var name: String {
        switch self {
        case .pink: "Pink"
        case .yellow: "Yellow"
        case .blue: "Blue"
        case .green: "Green"
        case .black: "Black"
        case .white: "White"
        }
    }
}
