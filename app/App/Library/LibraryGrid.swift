// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeLibrary
import KappeShelf
import SwiftUI

// The Library grid, grouped by day, newest first (Library-light.png).
//
// AppKit, not SwiftUI (Phase 13, step 3): a SwiftUI lazy grid makes every tile anew as it scrolls in, and
// at a fast flick (a new row every frame) that missed the frame one time in ten even with thumbnails
// decoded off the main thread at tile size. Here an NSCollectionView reuses a handful of tile views, and a
// reused tile only gets a new title, time, thumbnail and focus ring. Same tokens and the same interaction
// layer as the list rows (LibraryItemInteraction: click and ⌘/⇧-click selection, double-click to edit,
// the context menu, dragging out).

/// Grid measurements (Library-light.png), shared by the layout and the tiles.
@MainActor
enum LibraryGridMetrics {
    static let inset: CGFloat = Theme.Space.s24               // left, right and bottom; top comes from the view
    static let headerGap: CGFloat = 14                         // day title to its tiles
    static let titleFont = NSFont(name: Geist.medium.rawValue, size: 13) ?? .systemFont(ofSize: 13, weight: .medium)
    static let metaFont = NSFont(name: Geist.medium.rawValue, size: 11) ?? .systemFont(ofSize: 11, weight: .medium)
    static let dayFont = NSFont(name: Geist.semibold.rawValue, size: 15) ?? .systemFont(ofSize: 15, weight: .semibold)
    static let countFont = NSFont(name: Geist.regular.rawValue, size: 12) ?? .systemFont(ofSize: 12)

    static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    /// Thumbnail, 8, title, 2, app and time.
    static var tileHeight: CGFloat {
        LibraryStyle.tileHeight + Theme.Space.s8 + lineHeight(titleFont) + 2 + lineHeight(metaFont)
    }

    static var headerHeight: CGFloat { lineHeight(dayFont) }

    /// Columns and tile width for a grid `width` wide (inside the side insets).
    static func layout(for width: CGFloat) -> (columns: Int, tileWidth: CGFloat) {
        let columns = GridLayout.columns(for: Double(width))
        let gaps = CGFloat(GridLayout.columnGap) * CGFloat(columns - 1)
        // A hair under the exact width, so rounding never pushes the last tile to the next row.
        return (columns, max(1, (width - gaps) / CGFloat(columns) - 0.01))
    }
}

/// The grid in the Library's content area. `topInset`: space above the first day.
struct LibraryGrid: NSViewRepresentable {
    let model: LibraryModel
    let controller: LibraryWindowController
    var topInset: CGFloat = Theme.Space.s24

    func makeCoordinator() -> LibraryGridController { LibraryGridController(model: model, controller: controller) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.topInset = topInset
        return context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.topInset = topInset
    }
}

// MARK: - Controller

@MainActor
final class LibraryGridController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate,
    NSCollectionViewDelegateFlowLayout {
    let scrollView = NSScrollView()
    private let collectionView = LibraryCollectionView()
    private let layout = LibraryGridLayout()
    private let model: LibraryModel
    private weak var controller: LibraryWindowController?
    private var sections: [DaySection] = []
    private var indexPaths: [UUID: IndexPath] = [:]
    private var lastWidth: CGFloat = -1

    var topInset: CGFloat = Theme.Space.s24 {
        didSet { if topInset != oldValue { layout.invalidateLayout() } }
    }

    init(model: LibraryModel, controller: LibraryWindowController) {
        self.model = model
        self.controller = controller
        super.init()
        layout.minimumInteritemSpacing = CGFloat(GridLayout.columnGap)
        layout.minimumLineSpacing = LibraryStyle.rowGap
        layout.onWidth = { [weak self] width in self?.widthChanged(width) }

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = false   // the model owns the selection (the tiles' interaction layer)
        collectionView.backgroundColors = [.clear]
        collectionView.register(LibraryTileItem.self, forItemWithIdentifier: LibraryTileItem.identifier)
        collectionView.register(LibraryDayHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: LibraryDayHeader.identifier)
        collectionView.onEmptyClick = { [weak self] in self?.model.selection.clear() }

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false

        reloadSections()
        observeSections()
        observeSelection()
        observeMoves()
    }

    // MARK: Model

    private func observeSections() {
        withObservationTracking { _ = model.sections } onChange: { [weak self] in
            Task { @MainActor in
                self?.reloadSections()
                self?.observeSections()
            }
        }
    }

    private func observeSelection() {
        withObservationTracking { _ = model.selection } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshVisibleTiles()
                self?.observeSelection()
            }
        }
    }

    private func observeMoves() {
        withObservationTracking { _ = model.lastMoved } onChange: { [weak self] in
            Task { @MainActor in
                self?.scrollToMoved()
                self?.observeMoves()
            }
        }
    }

    /// New captures, days or filters reload the grid; the same captures with new details (a star, a
    /// title) only refresh the tiles on screen.
    private func reloadSections() {
        let new = model.sections
        let sameItems = new.count == sections.count && zip(new, sections).allSatisfy { a, b in
            a.id == b.id && a.captures.count == b.captures.count && a.captures.elementsEqual(b.captures, by: { $0.id == $1.id })
        }
        sections = new
        let changes = model.takeChanges()
        if sameItems {
            // Index updates (text recognised, a capture named) redraw only the tiles whose rows changed.
            if case let .rows(ids) = changes { refreshVisibleTiles(only: ids) } else { refreshVisibleTiles() }
            for case let header as LibraryDayHeader in collectionView.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader) {
                if let path = header.indexPath, sections.indices.contains(path.section) { header.configure(sections[path.section]) }
            }
            return
        }
        var paths: [UUID: IndexPath] = [:]
        paths.reserveCapacity(new.reduce(0) { $0 + $1.captures.count })
        for (s, section) in new.enumerated() {
            for (i, capture) in section.captures.enumerated() { paths[capture.id] = IndexPath(item: i, section: s) }
        }
        indexPaths = paths
        collectionView.reloadData()
    }

    private func refreshVisibleTiles(only ids: Set<UUID>? = nil) {
        if let ids, ids.isEmpty { return }
        for case let item as LibraryTileItem in collectionView.visibleItems() {
            guard let path = collectionView.indexPath(for: item), let capture = capture(at: path) else { continue }
            if let ids, !ids.contains(capture.id) { continue }
            item.configure(capture, model: model, controller: controller)
        }
    }

    /// The arrow keys moved the selection: its tile scrolls into view (as little as needed).
    private func scrollToMoved() {
        guard let id = model.lastMoved, let path = indexPaths[id] else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            collectionView.animator().scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        }
    }

    private func capture(at path: IndexPath) -> Capture? {
        guard sections.indices.contains(path.section), sections[path.section].captures.indices.contains(path.item) else { return nil }
        return sections[path.section].captures[path.item]
    }

    /// The grid's width changed: tile size, the columns the arrow keys move by, and the pixel size
    /// thumbnails are decoded at.
    private func widthChanged(_ width: CGFloat) {
        guard width != lastWidth else { return }
        lastWidth = width
        let (columns, tileWidth) = LibraryGridMetrics.layout(for: width - 2 * LibraryGridMetrics.inset)
        layout.itemSize = NSSize(width: tileWidth, height: LibraryGridMetrics.tileHeight)
        if model.gridColumns != columns { model.gridColumns = columns }
        let scale = collectionView.window?.backingScaleFactor ?? 2
        model.tilePixelSize = CGSize(width: (tileWidth * scale).rounded(.up), height: (LibraryStyle.tileHeight * scale).rounded(.up))
    }

    // MARK: Data source

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].captures.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: LibraryTileItem.identifier, for: indexPath)
        if let tile = item as? LibraryTileItem, let capture = capture(at: indexPath) {
            tile.configure(capture, model: model, controller: controller)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: LibraryDayHeader.identifier, for: indexPath)
        if let header = view as? LibraryDayHeader, sections.indices.contains(indexPath.section) {
            header.indexPath = indexPath
            header.configure(sections[indexPath.section])
        }
        return view
    }

    // MARK: Delegate

    /// A tile comes on screen: its thumbnail, and the rows around it ahead of the scroll.
    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        guard let capture = capture(at: indexPath) else { return }
        model.tileAppeared(capture)
        #if DEBUG
        BenchmarkProbe.fire(.libraryTileAppeared)
        #endif
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> NSSize {
        NSSize(width: collectionView.bounds.width, height: LibraryGridMetrics.headerHeight + (section == 0 ? topInset : 0))
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        insetForSectionAt section: Int) -> NSEdgeInsets {
        let last = section == sections.count - 1
        return NSEdgeInsets(top: LibraryGridMetrics.headerGap, left: LibraryGridMetrics.inset,
                            bottom: last ? LibraryGridMetrics.inset : LibraryStyle.sectionGap, right: LibraryGridMetrics.inset)
    }
}

// MARK: - Layout and collection view

/// Flow layout that sizes its tiles from the collection view's width before laying out.
final class LibraryGridLayout: NSCollectionViewFlowLayout {
    var onWidth: ((CGFloat) -> Void)?

    override func prepare() {
        if let width = collectionView?.bounds.width, width > 0 { onWidth?(width) }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }
}

/// A click on empty space clears the selection (tiles handle their own clicks).
final class LibraryCollectionView: NSCollectionView {
    var onEmptyClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)   // leave the search or note field, so the keys reach the Library
        let point = convert(event.locationInWindow, from: nil)
        if indexPathForItem(at: point) == nil { onEmptyClick?() }
    }
}

// MARK: - Day header

/// "Today  12 captures": the day, then its count.
final class LibraryDayHeader: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryDayHeader")
    var indexPath: IndexPath?
    private let title = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = LibraryGridMetrics.dayFont
        title.textColor = Theme.NS.ink
        count.font = LibraryGridMetrics.countFont
        count.textColor = Theme.NS.ink2
        for field in [title, count] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            addSubview(field)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LibraryGridMetrics.inset),
            title.bottomAnchor.constraint(equalTo: bottomAnchor),
            count.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: Theme.Space.s8),
            count.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            count.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -LibraryGridMetrics.inset),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ section: DaySection) {
        title.stringValue = section.title
        count.stringValue = LibraryStorage.countText(section.captures.count)
        setAccessibilityLabel("\(section.title), \(count.stringValue)")
    }
}

// MARK: - Tile

/// One reused tile: thumbnail (Surface while it loads), focus ring, title with star, app and time.
final class LibraryTileItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryTileItem")

    override func loadView() { view = LibraryTileView() }

    private var tile: LibraryTileView { view as! LibraryTileView }   // swiftlint:disable:this force_cast

    func configure(_ capture: Capture, model: LibraryModel, controller: LibraryWindowController?) {
        tile.configure(capture, model: model, controller: controller)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tile.resetForReuse()
    }
}

final class LibraryTileView: NSView {
    private let thumbnail = CALayer()
    private let image = CALayer()
    private let ring = CALayer()
    private let title = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let star = NSImageView()
    private let interaction = LibraryItemInteraction.ItemView()
    private var titleTrailing: NSLayoutConstraint!
    private var captureID: UUID?
    /// The capture whose thumbnail change is being observed (at most one pending observation per capture).
    private var observedID: UUID?
    private weak var model: LibraryModel?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false

        thumbnail.cornerRadius = Theme.Radius.thumbnail
        thumbnail.cornerCurve = .continuous
        thumbnail.masksToBounds = true
        image.contentsGravity = .resizeAspectFill
        image.actions = ["contents": NSNull()]   // a thumbnail appears at once, as before
        thumbnail.addSublayer(image)
        ring.borderWidth = 2
        ring.cornerRadius = Theme.Radius.thumbnail + 4   // the outline's outer edge
        ring.cornerCurve = .continuous
        ring.isHidden = true
        ring.actions = ["hidden": NSNull()]
        layer?.addSublayer(thumbnail)
        layer?.addSublayer(ring)

        title.font = LibraryGridMetrics.titleFont
        title.textColor = Theme.NS.ink
        meta.font = LibraryGridMetrics.metaFont
        meta.textColor = Theme.NS.ink2
        star.image = NSImage(named: "Icons/star-filled")
        star.image?.isTemplate = true
        star.contentTintColor = Theme.NS.ink
        star.imageScaling = .scaleProportionallyUpOrDown
        for view in [title, meta, star] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for field in [title, meta] {
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
            field.cell?.truncatesLastVisibleLine = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let textTop = LibraryStyle.tileHeight + Theme.Space.s8
        titleTrailing = title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.topAnchor.constraint(equalTo: topAnchor, constant: textTop),
            titleTrailing,
            star.widthAnchor.constraint(equalToConstant: 13),
            star.heightAnchor.constraint(equalToConstant: 13),
            star.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            star.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            meta.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            meta.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            meta.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
        ])

        // Clicks, the context menu and dragging out: the list rows' interaction layer, over the whole tile.
        interaction.frame = bounds
        interaction.autoresizingMask = [.width, .height]
        interaction.dragFrame = { bounds in
            // The thumbnail: the tile's top 133 pt (the interaction view is not flipped).
            NSRect(x: 0, y: bounds.height - LibraryStyle.tileHeight, width: bounds.width, height: LibraryStyle.tileHeight)
        }
        addSubview(interaction)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// VoiceOver press: selects the capture, as a click does.
    override func accessibilityPerformPress() -> Bool {
        guard let id = captureID, let model else { return false }
        model.click(id, modifier: .none)
        return true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumbnail.frame = CGRect(x: 0, y: 0, width: bounds.width, height: LibraryStyle.tileHeight)
        image.frame = thumbnail.bounds
        ring.frame = thumbnail.frame.insetBy(dx: -4, dy: -4)   // 2 pt Focus ring with a 2 pt gap (outline-offset 2)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        image.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    private func applyColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            thumbnail.backgroundColor = Theme.NS.s1.cgColor
            ring.borderColor = Theme.NS.ring.cgColor
        }
    }

    func configure(_ capture: Capture, model: LibraryModel, controller: LibraryWindowController?) {
        let changed = captureID != capture.id
        captureID = capture.id
        self.model = model
        interaction.id = capture.id
        interaction.model = model
        interaction.controller = controller
        let name = ShelfTitle.fallback(for: capture)
        if title.stringValue != name { title.stringValue = name }
        let detail = Self.meta(capture)
        if meta.stringValue != detail { meta.stringValue = detail }
        star.isHidden = !capture.starred
        titleTrailing.constant = capture.starred ? -(2 + 13 + 6) : -2
        let selected = model.selection.selected.contains(capture.id)
        ring.isHidden = !selected
        applyColours()
        setAccessibilityLabel(capture.starred ? "\(name), starred, \(detail)" : "\(name), \(detail)")
        setAccessibilitySelected(selected)
        setAccessibilityCustomActions(controller?.accessibilityActions(for: capture.id))
        if changed { image.contents = nil }
        showThumbnail()
    }

    /// The thumbnail now, and again whenever this capture's thumbnail changes (loaded, let go, edited).
    private func showThumbnail() {
        guard let model, let id = captureID else { return }
        // One observation per capture shown: a refresh of the same tile reads the thumbnail without adding another.
        let current = observedID == id ? model.thumbnail(id) : withObservationTracking { model.thumbnail(id) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.observedID == id { self.observedID = nil }
                guard self.captureID == id else { return }
                self.showThumbnail()
            }
        }
        observedID = id
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        image.contents = current
        CATransaction.commit()
    }

    func resetForReuse() {
        captureID = nil
        image.contents = nil
        ring.isHidden = true
    }

    /// "Fennick, 11:05" (the day is the header's).
    static func meta(_ capture: Capture) -> String {
        let time = timeFormatter.string(from: capture.createdAt)
        guard let app = capture.sourceAppName, !app.isEmpty else { return time }
        return "\(app), \(time)"
    }

    /// One formatter for every tile.
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "HH:mm"
        return f
    }()
}

// MARK: - Thumbnail (list rows, search results)

/// A thumbnail filling its frame (cropped), Surface while it loads.
struct LibraryThumbnail: View {
    let image: CGImage?
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Rectangle()
            .fill(Theme.s1)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }
            }
            .clipShape(shape)
    }
}
