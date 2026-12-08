// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// A smart redaction suggestion as the editor sees it: KappeVision finds them, the app converts them.
public struct RedactionCandidate: Equatable, Sendable, Identifiable {
    /// The suggestion's fingerprint, stored when dismissed and on the objects that hide it.
    public let id: String
    /// The short label: "Email", "Address".
    public let label: String
    /// Where it is, in image points (origin top left), padded: one rectangle per line.
    public let rects: [CGRect]

    public init(id: String, label: String, rects: [CGRect]) {
        self.id = id
        self.label = label
        self.rects = rects
    }
}

/// Hide with (Editor-redact-light.png): Blur, Pixelate, Solid.
public enum RedactionStyle: String, CaseIterable, Sendable {
    case blur, pixelate, solid

    public var title: String {
        switch self {
        case .blur: "Blur"
        case .pixelate: "Pixelate"
        case .solid: "Solid"
        }
    }

    public var kind: Annotation.Kind {
        switch self {
        case .blur: .blur
        case .pixelate: .pixelate
        case .solid: .solid
        }
    }

    /// Accepted suggestions are hidden as strongly as the editor can.
    public static let strength = EffectStrength.strong
}

extension EditorModel {
    /// The candidates still to review: not dismissed, and not hidden by an object (undoing an accept or
    /// deleting its object brings a suggestion back).
    public func pendingRedactions(_ candidates: [RedactionCandidate]) -> [RedactionCandidate] {
        let dismissed = Set(document.dismissedRedactions)
        let hidden = Set(document.annotations.compactMap(\.redactionID))
        return candidates.filter { !dismissed.contains($0.id) && !hidden.contains($0.id) }
    }

    /// Accepts `accepted` (each rectangle becomes an ordinary blur, pixelate or solid object that can be moved,
    /// resized or deleted) and dismisses `dismissed`, as one undo step. Returns the new objects' ids.
    @discardableResult
    public func resolveRedactions(accept accepted: [RedactionCandidate], style: RedactionStyle,
                                  dismiss dismissed: [String] = []) -> [UUID] {
        var created: [UUID] = []
        change { doc in
            let hidden = Set(doc.annotations.compactMap(\.redactionID))
            for candidate in accepted where !hidden.contains(candidate.id) {
                for rect in candidate.rects where rect.width > 0 && rect.height > 0 {
                    let annotation = Annotation(kind: style.kind, start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY),
                                                strength: style.kind.hasStrength ? RedactionStyle.strength : nil,
                                                redactionID: candidate.id, redactionLabel: candidate.label)
                    doc.annotations.append(annotation)
                    created.append(annotation.id)
                }
            }
            if !dismissed.isEmpty { doc.dismissRedactions(dismissed) }
        }
        return created
    }

    /// Dismisses suggestions for good (stored in the edit JSON), as one undo step.
    public func dismissRedactions(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        change { $0.dismissRedactions(ids) }
    }
}
