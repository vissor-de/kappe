// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// The annotations on one capture, stored as JSON in Application Support/Kappe/edits/<id>.json.
/// Geometry is in image points (pixels ÷ scale), origin top left, y down, so styles keep their
/// on-screen size on 1x and 2x captures alike. The renderer multiplies by `scale`.
public struct EditDocument: Codable, Equatable, Sendable {
    /// Bumped when the JSON layout changes; older files are migrated on load.
    /// 1: annotations. 2: blur and pixelate objects, crop, presentation (background and padding).
    /// 3: smart redaction: dismissed suggestions, solid objects, the suggestion an object hides.
    /// 4: cut out: the Remove background mask (`cutout`).
    /// 5: lift to layer: `lift` (mask, offset, scale, background, objects behind) replaces `cutout`.
    public static let currentSchema = 5

    public var schema: Int
    /// The original image in points.
    public var imageWidth: Double
    public var imageHeight: Double
    /// Pixels per point of the original (1 or 2, from the capture).
    public var scale: Double
    /// Bottom to top.
    public var annotations: [Annotation]
    /// The kept part of the original, in its pixels. nil: the whole image.
    public var crop: PixelRect?
    /// Background and padding around the (cropped) image.
    public var presentation: Presentation
    /// Smart redaction suggestions the user dismissed (their fingerprints, never the text), sorted.
    /// They are not offered again for this capture.
    public var dismissedRedactions: [String]
    /// Lift to layer (cut out): the subject as its own layer, with a background where it was. nil: no layer,
    /// the image is drawn as it is.
    public var lift: SubjectLift?

    public init(imageWidth: Double, imageHeight: Double, scale: Double, annotations: [Annotation] = [],
                crop: PixelRect? = nil, presentation: Presentation = Presentation(), dismissedRedactions: [String] = [],
                lift: SubjectLift? = nil) {
        schema = Self.currentSchema
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.scale = scale
        self.annotations = annotations
        self.crop = crop
        self.presentation = presentation
        self.dismissedRedactions = Array(Set(dismissedRedactions)).sorted()
        self.lift = lift
    }

    /// `cutout` is only read, from schema 4 files (see `migrated`).
    private enum CodingKeys: String, CodingKey {
        case schema, imageWidth, imageHeight, scale, annotations, crop, presentation, dismissedRedactions, lift, cutout
    }

    /// Version 1 files have no crop and no presentation, version 2 files no dismissals, version 3 files no
    /// cutout, version 4 files a `cutout` mask instead of a lift: see `migrated`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(Int.self, forKey: .schema)
        imageWidth = try c.decode(Double.self, forKey: .imageWidth)
        imageHeight = try c.decode(Double.self, forKey: .imageHeight)
        scale = try c.decode(Double.self, forKey: .scale)
        annotations = try c.decode([Annotation].self, forKey: .annotations)
        crop = try c.decodeIfPresent(PixelRect.self, forKey: .crop)
        presentation = try c.decodeIfPresent(Presentation.self, forKey: .presentation) ?? Presentation()
        dismissedRedactions = try c.decodeIfPresent([String].self, forKey: .dismissedRedactions) ?? []
        lift = try c.decodeIfPresent(SubjectLift.self, forKey: .lift)
        // Schema 4: Remove background kept the subject on a transparent background, in place.
        if schema < 5, lift == nil, let cutout = try c.decodeIfPresent(CutoutMask.self, forKey: .cutout) {
            lift = SubjectLift(mask: cutout, background: .colour(nil))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema)
        try c.encode(imageWidth, forKey: .imageWidth)
        try c.encode(imageHeight, forKey: .imageHeight)
        try c.encode(scale, forKey: .scale)
        try c.encode(annotations, forKey: .annotations)
        try c.encodeIfPresent(crop, forKey: .crop)
        try c.encode(presentation, forKey: .presentation)
        try c.encode(dismissedRedactions, forKey: .dismissedRedactions)
        try c.encodeIfPresent(lift, forKey: .lift)
    }

    /// Nothing changed: no objects, no crop, no background or padding, no lifted subject. Saving this
    /// reverts the image (dismissed suggestions are kept, see EditStorage.save).
    public var isUnedited: Bool { annotations.isEmpty && crop == nil && presentation == Presentation() && lift == nil }

    /// The annotations drawn behind the lifted subject: the lift's count, kept within `annotations`. 0 without a lift.
    public var behindCount: Int { min(max(0, lift?.behindCount ?? 0), annotations.count) }

    public var imageSize: CGSize { CGSize(width: imageWidth, height: imageHeight) }
    public var pixelSize: CGSize { CGSize(width: (imageWidth * scale).rounded(), height: (imageHeight * scale).rounded()) }
    /// The whole original in pixels.
    public var fullPixelRect: PixelRect { PixelRect(x: 0, y: 0, width: Int(pixelSize.width), height: Int(pixelSize.height)) }
    /// The visible part of the image in image points.
    public var contentRect: CGRect {
        guard let crop else { return CGRect(origin: .zero, size: imageSize) }
        let s = scale > 0 ? scale : 1
        return CGRect(x: Double(crop.x) / s, y: Double(crop.y) / s, width: Double(crop.width) / s, height: Double(crop.height) / s)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public enum LoadError: Error, Equatable {
        case newerSchema(Int)
    }

    public static func decode(_ data: Data) throws -> EditDocument {
        let doc = try JSONDecoder().decode(EditDocument.self, from: data)
        guard doc.schema <= currentSchema else { throw LoadError.newerSchema(doc.schema) }
        return doc.migrated()
    }

    /// Brings an older document to the current schema.
    /// 1 → 2: no crop, no background, no padding; every version 1 object kind is unchanged.
    /// 2 → 3: no dismissed suggestions; objects keep their kinds and hide no suggestion.
    /// 3 → 4: no removed background; everything else unchanged.
    /// 4 → 5: a `cutout` became a lift with that mask on background None, in place, nothing behind it
    /// (done while decoding, which still reads `cutout`); everything else unchanged.
    public func migrated() -> EditDocument {
        var doc = self
        if doc.schema < 2 {
            doc.crop = nil
            doc.presentation = Presentation()
            doc.schema = 2
        }
        if doc.schema < 3 {
            doc.dismissedRedactions = []
            for i in doc.annotations.indices {
                doc.annotations[i].redactionID = nil
                doc.annotations[i].redactionLabel = nil
            }
            doc.schema = 3
        }
        if doc.schema < 4 {
            doc.lift = nil
            doc.schema = 4
        }
        if doc.schema < 5 {
            if var lift = doc.lift {
                lift.offset = .zero
                lift.scale = 1
                lift.behindCount = 0
                doc.lift = lift
            }
            doc.schema = 5
        }
        return doc
    }

    // MARK: Smart redaction

    /// Adds fingerprints to the dismissed list (kept sorted, no duplicates).
    public mutating func dismissRedactions<S: Sequence>(_ ids: S) where S.Element == String {
        dismissedRedactions = Array(Set(dismissedRedactions).union(ids)).sorted()
    }

    // MARK: Editing helpers

    public func index(of id: UUID) -> Int? { annotations.firstIndex { $0.id == id } }

    public subscript(id: UUID) -> Annotation? {
        get { index(of: id).map { annotations[$0] } }
        set {
            guard let i = index(of: id) else { return }
            if let newValue { annotations[i] = newValue } else { annotations.remove(at: i) }
        }
    }

    /// The number the next step gets: one more than the highest.
    public var nextStepNumber: Int {
        (annotations.compactMap { $0.kind == .step ? $0.number : nil }.max() ?? 0) + 1
    }

    /// Steps numbered 1, 2, 3… in their current number order, so a deleted step leaves no gap.
    public mutating func renumberSteps() {
        let steps = annotations.indices
            .filter { annotations[$0].kind == .step }
            .sorted { (annotations[$0].number ?? 0, $0) < (annotations[$1].number ?? 0, $1) }
        for (n, i) in steps.enumerated() { annotations[i].number = n + 1 }
    }

    public mutating func delete(_ ids: Set<UUID>) {
        let keptBehind = behindCount - annotations.prefix(behindCount).filter { ids.contains($0.id) }.count
        lift?.behindCount = keptBehind
        annotations.removeAll { ids.contains($0.id) }
        renumberSteps()
    }

    /// Copies, offset by `offset` points, placed on top. Copied steps get the next numbers. Returns the new ids.
    @discardableResult
    public mutating func duplicate(_ ids: Set<UUID>, offset: CGFloat = 16) -> [UUID] {
        var created: [UUID] = []
        for original in annotations where ids.contains(original.id) {
            var copy = original
            copy.id = UUID()
            copy.offset(by: CGVector(dx: offset, dy: offset))
            // A copy hides no suggestion of its own.
            copy.redactionID = nil
            copy.redactionLabel = nil
            if copy.kind == .step { copy.number = nextStepNumber }
            annotations.append(copy)
            created.append(copy.id)
        }
        return created
    }

    public enum Arrange { case front, back, forward, backward }

    public mutating func arrange(_ ids: Set<UUID>, _ arrange: Arrange) {
        let moving = annotations.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        // With a lifted subject, Bring to Front puts the objects in front of it and Send to Back behind it;
        // the others keep their side. Forward and backward keep the count, so a step can cross the subject.
        let stillBehind = behindCount - annotations.prefix(behindCount).filter { ids.contains($0.id) }.count
        switch arrange {
        case .front:
            annotations.removeAll { ids.contains($0.id) }
            annotations.append(contentsOf: moving)
            lift?.behindCount = stillBehind
        case .back:
            annotations.removeAll { ids.contains($0.id) }
            annotations.insert(contentsOf: moving, at: 0)
            lift?.behindCount = stillBehind + moving.count
        case .forward:
            for i in annotations.indices.reversed() where ids.contains(annotations[i].id) && i + 1 < annotations.count
                && !ids.contains(annotations[i + 1].id) {
                annotations.swapAt(i, i + 1)
            }
        case .backward:
            for i in annotations.indices where ids.contains(annotations[i].id) && i > 0 && !ids.contains(annotations[i - 1].id) {
                annotations.swapAt(i, i - 1)
            }
        }
    }
}

/// One vector object on top of the image.
public struct Annotation: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case arrow, line, rectangle, ellipse, text, highlighter, step
        /// Schema 2: effects on the original's pixels, always drawn below the other objects.
        case blur, pixelate
        /// Schema 3: an opaque box in the object's colour (Editor-redact-light.png, Hide with Solid).
        /// Drawn with the effects, below the other objects.
        case solid

        public var isEffect: Bool { self == .blur || self == .pixelate || self == .solid }
        /// Blur and pixelate have a strength; solid has a colour.
        public var hasStrength: Bool { self == .blur || self == .pixelate }
        /// Drawn by dragging a box (two corners, corner handles).
        public var isBox: Bool { [.rectangle, .ellipse, .highlighter, .blur, .pixelate, .solid].contains(self) }
    }

    public var id: UUID
    public var kind: Kind
    /// Arrow and line: tail and head. Rectangle, ellipse, highlighter: two opposite corners.
    /// Text: top-left corner of the label. Step: centre.
    public var start: CGPoint
    public var end: CGPoint
    /// Curved arrow: the curve's control point.
    public var control: CGPoint?
    public var color: PaletteColor
    public var width: StrokeWidth
    public var arrowStyle: ArrowStyle
    public var text: String?
    public var fontSize: TextSize?
    public var number: Int?
    /// Blur and pixelate.
    public var strength: EffectStrength?
    /// Schema 3: the smart redaction suggestion this object hides (its fingerprint), so the suggestion
    /// is not offered again while the object exists, and its label for the canvas ("Email hidden").
    public var redactionID: String?
    public var redactionLabel: String?
    /// Hidden with the Layers panel's eye: kept, but not drawn, exported or hit. Missing in the JSON: false.
    public var hidden: Bool

    public init(id: UUID = UUID(), kind: Kind, start: CGPoint, end: CGPoint, control: CGPoint? = nil,
                color: PaletteColor? = nil, width: StrokeWidth = .regular, arrowStyle: ArrowStyle = .straight,
                text: String? = nil, fontSize: TextSize? = nil, number: Int? = nil, strength: EffectStrength? = nil,
                redactionID: String? = nil, redactionLabel: String? = nil, hidden: Bool = false) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.control = control
        self.color = color ?? PaletteColor.default(for: kind)
        self.width = width
        self.arrowStyle = arrowStyle
        self.text = text
        self.fontSize = fontSize ?? (kind == .text ? .small : nil)
        self.number = number
        self.strength = strength ?? (kind.hasStrength ? .medium : nil)
        self.redactionID = redactionID
        self.redactionLabel = redactionLabel
        self.hidden = hidden
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, start, end, control, color, width, arrowStyle, text, fontSize, number, strength, redactionID,
             redactionLabel, hidden
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        start = try c.decode(CGPoint.self, forKey: .start)
        end = try c.decode(CGPoint.self, forKey: .end)
        control = try c.decodeIfPresent(CGPoint.self, forKey: .control)
        color = try c.decode(PaletteColor.self, forKey: .color)
        width = try c.decode(StrokeWidth.self, forKey: .width)
        arrowStyle = try c.decode(ArrowStyle.self, forKey: .arrowStyle)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        fontSize = try c.decodeIfPresent(TextSize.self, forKey: .fontSize)
        number = try c.decodeIfPresent(Int.self, forKey: .number)
        strength = try c.decodeIfPresent(EffectStrength.self, forKey: .strength)
        redactionID = try c.decodeIfPresent(String.self, forKey: .redactionID)
        redactionLabel = try c.decodeIfPresent(String.self, forKey: .redactionLabel)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
    }

    /// As the synthesized encoding was, plus `hidden` only when true (files without hidden objects are unchanged).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encodeIfPresent(control, forKey: .control)
        try c.encode(color, forKey: .color)
        try c.encode(width, forKey: .width)
        try c.encode(arrowStyle, forKey: .arrowStyle)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(fontSize, forKey: .fontSize)
        try c.encodeIfPresent(number, forKey: .number)
        try c.encodeIfPresent(strength, forKey: .strength)
        try c.encodeIfPresent(redactionID, forKey: .redactionID)
        try c.encodeIfPresent(redactionLabel, forKey: .redactionLabel)
        if hidden { try c.encode(hidden, forKey: .hidden) }
    }

    public mutating func offset(by v: CGVector) {
        start.x += v.dx; start.y += v.dy
        end.x += v.dx; end.y += v.dy
        if let c = control { control = CGPoint(x: c.x + v.dx, y: c.y + v.dy) }
    }

    /// The normalized rectangle of a box-like object.
    public var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    /// Whether this kind uses the Width and Colour settings.
    public var hasWidth: Bool { [.arrow, .line, .rectangle, .ellipse].contains(kind) }
}

/// Colours of the editor inspector (Editor-light.png), in order. Nothing else is offered.
public enum PaletteColor: String, Codable, Sendable, CaseIterable {
    case pink = "#F43F72", yellow = "#FCCB45", blue = "#3B82F6", green = "#22C55E", black = "#0B0B0B", white = "#FFFFFF"

    public static func `default`(for kind: Annotation.Kind) -> PaletteColor {
        switch kind {
        case .highlighter: .yellow
        case .solid: .black
        default: .pink
        }
    }

    public var rgb: (r: CGFloat, g: CGFloat, b: CGFloat) {
        let v = UInt32(rawValue.dropFirst(), radix: 16) ?? 0
        return (CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
    }

    public func cgColor(alpha: CGFloat = 1) -> CGColor {
        let c = rgb
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }

    /// Text drawn on a filled label of this colour: white, or Ink on the light ones.
    public var labelInk: CGColor {
        self == .yellow || self == .white ? PaletteColor.black.cgColor() : PaletteColor.white.cgColor()
    }
}

/// Width segmented control: Thin, Regular, Bold.
public enum StrokeWidth: String, Codable, Sendable, CaseIterable {
    case thin, regular, bold

    /// Line width in points. Regular is the design's arrow (4) and rectangle (3) stroke;
    /// Thin is half of it and Bold double.
    public func points(for kind: Annotation.Kind) -> CGFloat {
        let regular: CGFloat = (kind == .rectangle || kind == .ellipse) ? 3 : 4
        switch self {
        case .thin: return regular / 2
        case .regular: return regular
        case .bold: return regular * 2
        }
    }
}

public enum ArrowStyle: String, Codable, Sendable, CaseIterable {
    case straight, curved
}

/// Text sizes from the type scale in design/tokens.json: body 13 (the design's label), title 20, display 28.
public enum TextSize: String, Codable, Sendable, CaseIterable {
    case small, medium, large

    public var points: CGFloat {
        switch self {
        case .small: 13
        case .medium: 20
        case .large: 28
        }
    }
}
