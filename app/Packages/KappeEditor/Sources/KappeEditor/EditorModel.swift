// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Observation

/// Tools of the editor's tool rail (Editor-light.png), top to bottom.
public enum EditorTool: String, CaseIterable, Sendable {
    case select, arrow, rectangle, ellipse, line, text, highlighter, step
    case blur, pixelate, crop
    /// Cut out (Phase 10): click elements of the screenshot to lift them off their background.
    case cutout

    public var title: String {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .text: "Text"
        case .highlighter: "Highlight"
        case .step: "Steps"
        case .blur: "Blur"
        case .pixelate: "Pixelate"
        case .crop: "Crop"
        case .cutout: "Cut out"
        }
    }

    /// Single-key shortcut. The design shows none, so these follow the Phase 6 briefs (C for crop);
    /// B and P for blur and pixelate, and K for cut out, are Kappe's own.
    public var key: Character? {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .line: "l"
        case .rectangle: "r"
        case .ellipse: "o"
        case .text: "t"
        case .highlighter: "h"
        case .step: "n"
        case .blur: "b"
        case .pixelate: "p"
        case .crop: "c"
        case .cutout: "k"
        }
    }

    public var isAvailable: Bool { true }

    public var kind: Annotation.Kind? {
        switch self {
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .text: .text
        case .highlighter: .highlighter
        case .step: .step
        case .blur: .blur
        case .pixelate: .pixelate
        default: nil
        }
    }
}

/// The style the next object of a kind gets: the last one chosen in the inspector.
public struct ToolStyle: Equatable, Sendable {
    public var color: PaletteColor
    public var width: StrokeWidth = .regular
    public var arrowStyle: ArrowStyle = .straight
    public var textSize: TextSize = .small
    public var strength: EffectStrength = .medium
}

/// One editing session: the document, selection, tool, styles and undo history.
/// Pure model; the app's canvas turns mouse events into these calls.
@MainActor
@Observable
public final class EditorModel {
    public private(set) var document: EditDocument
    /// Selected objects. Selecting any deselects the lifted subject.
    public var selection: Set<UUID> = [] {
        didSet { if !selection.isEmpty, subjectSelected { subjectSelected = false } }
    }
    /// The lifted subject is selected (the Layers panel's Subject row, or a click on it). Never together with
    /// objects, and only while the document has a lift.
    public private(set) var subjectSelected = false
    /// What Blur and Colour start from when switched to: the last amount (60 at first) and the last colour
    /// (None at first).
    public private(set) var lastLiftBlur: Double = 60
    public private(set) var lastLiftColour: LiftColour?
    public var tool: EditorTool = .arrow {
        didSet {
            guard tool != oldValue else { return }
            if tool != .select {
                selection = []
                subjectSelected = false
            }
            if tool == .crop { beginCrop(returningTo: oldValue) } else if oldValue == .crop { cropDraft = nil }
        }
    }
    /// Crop mode: the rectangle being chosen, in the original's pixels. nil outside crop mode.
    public private(set) var cropDraft: PixelRect?
    public var cropAspect: CropAspect = .free
    @ObservationIgnored private var toolBeforeCrop: EditorTool = .select
    /// The background the Background switch turns on: the last one chosen.
    public private(set) var lastBackground: PresentationBackground = .light
    public private(set) var styles: [Annotation.Kind: ToolStyle]
    /// A text object being typed into.
    public var editingText: UUID?
    @ObservationIgnored private var history = EditHistory()
    /// Bumped on every change, for "unsaved changes".
    public private(set) var revision = 0
    public private(set) var savedRevision = 0

    public init(document: EditDocument) {
        self.document = document
        styles = Dictionary(uniqueKeysWithValues: Annotation.Kind.allCases.map { ($0, ToolStyle(color: .default(for: $0))) })
        if document.presentation.background != .none { lastBackground = document.presentation.background }
    }

    /// The background new presentations start with (window capture's choice, when it has one).
    public func setDefaultBackground(_ background: PresentationBackground) {
        if background != .none, document.presentation.background == .none { lastBackground = background }
    }

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }
    public var hasUnsavedChanges: Bool { revision != savedRevision }
    public func markSaved() { savedRevision = revision }

    public var selectedAnnotations: [Annotation] { document.annotations.filter { selection.contains($0.id) } }

    /// The kind the inspector shows: the selection's (when all alike), else the tool's.
    public var inspectedKind: Annotation.Kind? {
        let kinds = Set(selectedAnnotations.map(\.kind))
        if kinds.count == 1 { return kinds.first }
        if !selection.isEmpty { return nil }
        return tool.kind
    }

    public func style(for kind: Annotation.Kind) -> ToolStyle { styles[kind] ?? ToolStyle(color: .default(for: kind)) }

    // MARK: Changes (each undoable)

    /// Every change goes through here: one undo step.
    public func change(_ body: (inout EditDocument) -> Void) {
        var next = document
        body(&next)
        guard next != document else { return }
        history.record(document)
        document = next
        revision += 1
    }

    /// For drags: record once at the start, then `update` freely, then `endGesture`.
    public func beginGesture() { history.record(document) }

    public func update(_ body: (inout EditDocument) -> Void) {
        var next = document
        body(&next)
        guard next != document else { return }
        document = next
        revision += 1
    }

    public func endGesture() { history.discardIfUnchanged(document) }

    public func undo() {
        guard let previous = history.undo(document) else { return }
        document = previous
        if document.lift == nil { subjectSelected = false }
        selection = selection.filter { document.index(of: $0) != nil }
        editingText = nil
        revision += 1
    }

    public func redo() {
        guard let next = history.redo(document) else { return }
        document = next
        if document.lift == nil { subjectSelected = false }
        selection = selection.filter { document.index(of: $0) != nil }
        editingText = nil
        revision += 1
    }

    // MARK: Creating

    /// A new object of the current tool's kind at `point`, inside a gesture (the drag sizes it).
    /// Text and steps are complete at once.
    @discardableResult
    public func create(at point: CGPoint) -> UUID? {
        guard let kind = tool.kind else { return nil }
        let style = style(for: kind)
        var annotation = Annotation(kind: kind, start: point, end: point, color: style.color, width: style.width,
                                    arrowStyle: style.arrowStyle, text: kind == .text ? "" : nil,
                                    fontSize: kind == .text ? style.textSize : nil,
                                    strength: kind.hasStrength ? style.strength : nil)
        if kind == .step { annotation.number = document.nextStepNumber }
        beginGesture()
        update { $0.annotations.append(annotation) }
        selection = [annotation.id]
        if kind == .text { editingText = annotation.id }
        return annotation.id
    }

    /// While creating: the dragged corner or head.
    public func drag(_ id: UUID, to point: CGPoint, constrain: Bool) {
        update { doc in
            guard var a = doc[id] else { return }
            switch a.kind {
            case .arrow, .line:
                a.end = constrain ? Geometry.constrainAngle(from: a.start, to: point) : point
                if a.kind == .arrow, a.arrowStyle == .curved { a.control = Annotation.defaultControl(from: a.start, to: a.end) }
            case .rectangle, .ellipse, .highlighter, .blur, .pixelate, .solid:
                a.end = constrain ? Geometry.constrainSquare(from: a.start, to: point) : point
            case .text, .step:
                return
            }
            doc[id] = a
        }
    }

    /// Ends a create gesture. Objects too small to see (a click without a drag) are dropped.
    public func finishCreate(_ id: UUID) {
        if let a = document[id], (a.kind == .arrow || a.kind == .line || a.kind.isBox) {
            let tooSmall = a.kind == .arrow || a.kind == .line
                ? hypot(a.end.x - a.start.x, a.end.y - a.start.y) < 4
                : a.rect.width < 4 || a.rect.height < 4
            if tooSmall {
                update { $0.annotations.removeAll { $0.id == id } }
                selection.remove(id)
            }
        }
        endGesture()
    }

    // MARK: Text

    public func setText(_ id: UUID, _ text: String) {
        update { doc in doc[id]?.text = text }
    }

    /// Ends typing; an empty label is removed.
    public func finishText() {
        guard let id = editingText else { return }
        editingText = nil
        if let a = document[id], (a.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            update { $0.annotations.removeAll { $0.id == id } }
            selection.remove(id)
        }
        endGesture()
    }

    public func beginEditingText(_ id: UUID) {
        guard document[id]?.kind == .text else { return }
        beginGesture()
        selection = [id]
        editingText = id
    }

    // MARK: Selection edits

    public func hitTest(_ point: CGPoint, tolerance: CGFloat) -> UUID? {
        document.annotations.last { !$0.hidden && $0.hit(point, tolerance: tolerance) }?.id
    }

    /// What a click at `point` (image points) hits, front to back: the objects in front of the lifted subject,
    /// the subject's pixels where it is drawn, then the objects behind it. Hidden layers are not hit.
    public enum Layer: Equatable { case object(UUID), subject }

    public func hitLayer(_ point: CGPoint, tolerance: CGFloat) -> Layer? {
        let annotations = document.annotations
        let behind = document.behindCount
        for i in annotations.indices.reversed() {
            if i == behind - 1, let lift = document.lift, lift.contains(point, scale: document.scale) { return .subject }
            if !annotations[i].hidden, annotations[i].hit(point, tolerance: tolerance) { return .object(annotations[i].id) }
        }
        if behind == 0, let lift = document.lift, lift.contains(point, scale: document.scale) { return .subject }
        return nil
    }

    /// Selects the lifted subject (and nothing else).
    public func selectSubject() {
        guard document.lift != nil else { return }
        selection = []
        subjectSelected = true
    }

    public func deselectAll() {
        selection = []
        subjectSelected = false
    }

    /// A handle of a selected object near `point`.
    public func handle(at point: CGPoint, tolerance: CGFloat) -> (id: UUID, handle: Handle)? {
        for a in document.annotations.reversed() where selection.contains(a.id) && !a.hidden {
            for (handle, p) in a.handles where hypot(p.x - point.x, p.y - point.y) <= tolerance {
                return (a.id, handle)
            }
        }
        return nil
    }

    public func moveSelection(by v: CGVector) {
        update { doc in
            for i in doc.annotations.indices where selection.contains(doc.annotations[i].id) {
                doc.annotations[i].offset(by: v)
            }
        }
    }

    public func move(_ handle: Handle, of id: UUID, to point: CGPoint, constrain: Bool) {
        update { doc in doc[id]?.move(handle, to: point, constrain: constrain) }
    }

    public func deleteSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        change { $0.delete(ids) }
        selection = []
    }

    public func duplicateSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        var created: [UUID] = []
        change { created = $0.duplicate(ids) }
        selection = Set(created)
    }

    public func arrange(_ arrange: EditDocument.Arrange) {
        let ids = selection
        change { $0.arrange(ids, arrange) }
    }

    public func selectAll() {
        tool = .select
        selection = Set(document.annotations.map(\.id))
    }

    // MARK: Inspector

    public func setColor(_ color: PaletteColor) {
        apply { $0.color = color } style: { $0.color = color }
    }

    public func setWidth(_ width: StrokeWidth) {
        apply { $0.width = width } style: { $0.width = width }
    }

    public func setArrowStyle(_ arrowStyle: ArrowStyle) {
        apply { a in
            guard a.kind == .arrow else { return }
            a.arrowStyle = arrowStyle
            a.control = arrowStyle == .curved ? Annotation.defaultControl(from: a.start, to: a.end) : nil
        } style: { $0.arrowStyle = arrowStyle }
    }

    public func setTextSize(_ size: TextSize) {
        apply { a in if a.kind == .text { a.fontSize = size } } style: { $0.textSize = size }
    }

    public func setStrength(_ strength: EffectStrength) {
        apply { a in if a.kind.hasStrength { a.strength = strength } } style: { $0.strength = strength }
    }

    /// Changes the selected objects (one undo step) and the style new objects of the shown kind get.
    private func apply(_ change: (inout Annotation) -> Void, style: (inout ToolStyle) -> Void) {
        if let kind = inspectedKind { style(&styles[kind, default: ToolStyle(color: .default(for: kind))]) }
        let ids = selection
        guard !ids.isEmpty else { return }
        self.change { doc in
            for i in doc.annotations.indices where ids.contains(doc.annotations[i].id) { change(&doc.annotations[i]) }
        }
    }

    /// The value the inspector shows for the current selection or tool.
    public var shownStyle: ToolStyle? {
        guard let kind = inspectedKind else { return nil }
        if let a = selectedAnnotations.first {
            return ToolStyle(color: a.color, width: a.width, arrowStyle: a.arrowStyle, textSize: a.fontSize ?? .small,
                             strength: a.strength ?? .medium)
        }
        return style(for: kind)
    }

    // MARK: Presentation

    /// The Background switch: on brings back the last background chosen.
    public func setBackgroundEnabled(_ on: Bool) {
        let background = on ? lastBackground : .none
        change { $0.presentation.background = background }
    }

    public func setBackground(_ background: PresentationBackground) {
        if background != .none { lastBackground = background }
        change { $0.presentation.background = background }
    }

    public func setPadding(_ padding: Int) {
        change { $0.presentation.padding = max(0, padding) }
    }

    // MARK: Crop

    public var isCropping: Bool { cropDraft != nil }
    public var cropRatio: Double? { cropAspect.ratio(image: document.fullPixelRect) }

    private func beginCrop(returningTo previous: EditorTool) {
        if editingText != nil { finishText() }
        toolBeforeCrop = previous == .crop ? .select : previous
        cropDraft = document.crop ?? document.fullPixelRect
        cropAspect = .free
    }

    /// Return or Apply crop: the draft becomes the document's crop (the whole image removes it), one undo step.
    public func applyCrop() {
        guard let draft = cropDraft else { return }
        let crop: PixelRect? = draft == document.fullPixelRect ? nil : draft
        change { $0.crop = crop }
        tool = toolBeforeCrop
    }

    /// Escape: leaves crop mode, nothing changed.
    public func cancelCrop() {
        guard isCropping else { return }
        tool = toolBeforeCrop
    }

    /// Reset: the whole image, Free.
    public func resetCrop() {
        guard isCropping else { return }
        cropAspect = .free
        cropDraft = document.fullPixelRect
    }

    public func setCropAspect(_ aspect: CropAspect) {
        guard let draft = cropDraft else { return }
        cropAspect = aspect
        cropDraft = CropMath.apply(aspect, to: draft, image: document.fullPixelRect)
    }

    public func setCropField(_ field: CropMath.Field, _ value: Int) {
        guard let draft = cropDraft else { return }
        cropDraft = CropMath.set(field, to: value, of: draft, ratio: cropRatio, image: document.fullPixelRect)
    }

    /// Dragging a corner of the crop, `point` in pixels.
    public func moveCropCorner(_ corner: CropMath.Corner, to point: CGPoint) {
        guard let draft = cropDraft else { return }
        cropDraft = CropMath.move(corner, of: draft, to: point, ratio: cropRatio, image: document.fullPixelRect)
    }

    /// Dragging out a new crop from `anchor` to `point`, in pixels.
    public func spanCrop(from anchor: CGPoint, to point: CGPoint) {
        guard isCropping else { return }
        cropDraft = CropMath.span(from: anchor, to: point, ratio: cropRatio, image: document.fullPixelRect)
    }

    public func moveCrop(dx: Int, dy: Int) {
        guard let draft = cropDraft else { return }
        cropDraft = CropMath.offset(draft, dx: dx, dy: dy, image: document.fullPixelRect)
    }

    // MARK: Cut out

    /// Lift to layer: the subject becomes its own layer (replacing any lifted before), one undo step.
    public func setLift(_ lift: SubjectLift) {
        change { $0.lift = lift }
    }

    /// The lifted subject's background, one undo step. Offset and scale are kept when it changes to Original
    /// or Blur, which ignore them, so switching back to Colour puts the subject where it was.
    public func setLiftBackground(_ background: LiftBackground) {
        remember(background)
        change { $0.lift?.background = background }
    }

    /// The Background control's three choices: Blur and Colour come back with the last amount and colour.
    public enum LiftBackgroundKind: Hashable, CaseIterable { case original, blur, colour }

    public func setLiftBackgroundKind(_ kind: LiftBackgroundKind) {
        switch kind {
        case .original: setLiftBackground(.original)
        case .blur: setLiftBackground(.blur(amount: lastLiftBlur))
        case .colour: setLiftBackground(.colour(lastLiftColour))
        }
    }

    /// The Blur slider: `live` while dragging, inside `beginGesture`/`endGesture`, so a drag is one undo step.
    public func setLiftBlur(_ amount: Double, live: Bool) {
        guard case .blur? = document.lift?.background else { return }
        let background = LiftBackground.blur(amount: amount).clamped
        remember(background)
        if live { update { $0.lift?.background = background } } else { change { $0.lift?.background = background } }
    }

    private func remember(_ background: LiftBackground) {
        switch background {
        case .blur(let amount): lastLiftBlur = min(max(amount, LiftBackground.amountRange.lowerBound), LiftBackground.amountRange.upperBound)
        case .colour(let colour): lastLiftColour = colour
        case .original: break
        }
    }

    /// The Layers panel's eye on an object, one undo step.
    public func setHidden(_ id: UUID, _ hidden: Bool) {
        change { $0[id]?.hidden = hidden }
        if hidden { selection.remove(id) }
    }

    public func setSubjectHidden(_ hidden: Bool) {
        change { $0.lift?.subjectHidden = hidden }
        if hidden { subjectSelected = false }
    }

    public func setBackgroundHidden(_ hidden: Bool) {
        change { $0.lift?.backgroundHidden = hidden }
    }

    /// Moves the subject by `delta` image points, one undo step. Only with a Colour background.
    public func moveLift(by delta: CGVector) {
        change { doc in
            guard let lift = doc.lift, lift.background.allowsMoving else { return }
            doc.lift?.offset = CGPoint(x: lift.offset.x + delta.dx, y: lift.offset.y + delta.dy)
        }
    }

    /// Moves or resizes the subject during a drag (inside `beginGesture`/`endGesture`, so the drag is one undo
    /// step): its offset and scale become `placement`'s. Only with a Colour background.
    public func setLiftPlacement(_ placement: SubjectLift) {
        update { doc in
            guard let lift = doc.lift, lift.background.allowsMoving else { return }
            doc.lift?.offset = placement.offset
            doc.lift?.scale = placement.scale
        }
    }

    @ObservationIgnored private var lastNudge: (time: Date, revision: Int)?

    /// Arrow keys: moves the subject by `delta`. A press is one undo step, but presses less than a second
    /// apart (with nothing else changed in between) merge into the first one's. Only with a Colour background.
    public func nudgeLift(by delta: CGVector, now: Date = Date()) {
        guard let lift = document.lift, lift.background.allowsMoving else { return }
        let offset = CGPoint(x: lift.offset.x + delta.dx, y: lift.offset.y + delta.dy)
        if let last = lastNudge, last.revision == revision, now.timeIntervalSince(last.time) < 1 {
            update { $0.lift?.offset = offset }
        } else {
            change { $0.lift?.offset = offset }
        }
        lastNudge = (now, revision)
    }

    /// The layer list: drops object `id` before row `gap` (see LayerList.move), one undo step.
    public func moveLayer(_ id: UUID, toGap gap: Int) {
        change { $0 = LayerList.move(id, toGap: gap, in: $0) }
    }

    /// Resizes the subject around its centre (clamped to 0.1…8), one undo step. Only with a Colour background.
    public func scaleLift(to scale: Double) {
        change { doc in
            guard let lift = doc.lift, lift.background.allowsMoving else { return }
            doc.lift?.scale = scale
        }
    }

    /// How many objects, from the bottom, are drawn behind the subject (kept within the objects), one undo step.
    public func setBehindCount(_ count: Int) {
        change { doc in
            guard doc.lift != nil else { return }
            doc.lift?.behindCount = min(max(0, count), doc.annotations.count)
        }
    }

    /// Puts the subject back into the screenshot, one undo step.
    public func removeLift() {
        change { $0.lift = nil }
        subjectSelected = false
    }

    /// Replaces the whole document (revert), as one undo step.
    public func replaceDocument(_ document: EditDocument) {
        change { $0 = document }
        selection = []
        editingText = nil
        subjectSelected = false
    }
}
