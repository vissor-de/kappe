// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
import KappeShelf
import Observation
import OSLog

/// Ask your library (Ask-light.png) as the Library shows it: the question, where answering is, the
/// answer and the captures to show, in order. KappeIntelligence produces it; the model only holds it.
public struct AskDisplay: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case working
        /// The model answered; `ids` are the captures it used (possibly none).
        case answered
        /// No answer could be written; `ids` are the plain search results.
        case fallback
        /// Nothing matched the question.
        case nothingFound
    }

    public var question: String
    public var phase: Phase
    public var answer: String?
    public var ids: [UUID]

    public init(question: String, phase: Phase, answer: String? = nil, ids: [UUID] = []) {
        self.question = question
        self.phase = phase
        self.answer = answer
        self.ids = ids
    }
}

/// The Library's content: every capture in the index (kept current by a database observation),
/// the sidebar filter, the view mode, sorting, selection and thumbnails. The app's views only draw this.
@MainActor
@Observable
public final class LibraryModel {
    public enum ViewMode: String, Sendable { case grid, list }

    public private(set) var captures: [Capture] = []
    /// False until the first observation result arrives (so the empty state does not flash).
    public private(set) var loaded = false
    public var filter: LibraryFilter = .all { didSet { if filter != oldValue { selection.clear(); recompute() } } }
    public var viewMode: ViewMode = .grid
    public var sort: ListSort = .standard { didSet { recompute() } }
    public var selection = ShelfSelection()
    /// Search text: filters live (150 ms after typing stops) within the current sidebar filter.
    public var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    /// Results for the current query, newest first; nil while not searching.
    public private(set) var searchHits: [SearchHit]? {
        didSet { hitIndex = Dictionary((searchHits ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    /// `searchHits` by id: every result tile looks its hit up (a scan per tile was quadratic, 1.3 s for 5,000 results).
    @ObservationIgnored private var hitIndex: [UUID: SearchHit] = [:]
    /// `captures` by id.
    @ObservationIgnored private var captureIndex: [UUID: Capture] = [:]
    public var isSearching: Bool { searchHits != nil && !askMode }
    /// Ask mode of the search field (Ask-light.png): the header reads "Ask" and the content shows the answer.
    public var askMode = false {
        didSet {
            guard askMode != oldValue else { return }
            ask = nil
            askQuestion = ""
            selection.clear()
            detailOpen = askMode || viewMode == .grid   // the list hides the pane until Return
            recompute()
        }
    }
    /// The question as typed.
    public var askQuestion = ""
    /// The last question's state; nil before the first question.
    public var ask: AskDisplay? {
        didSet {
            guard ask != oldValue else { return }
            recompute()
            // Ask-light.png: the best match is selected and shown in the detail pane.
            if let first = visible.first, ask?.phase == .answered || ask?.phase == .fallback {
                selection.click(first.id, modifier: .none, order: order)
                detailOpen = true
            } else {
                selection.clear()
            }
        }
    }
    /// The detail pane. Shown for the selection in the grid (Library-light.png), hidden in the list
    /// (Library-list-light.png); Return shows it, Escape hides it.
    public var detailOpen = true
    /// Grid columns as laid out, for the arrow keys.
    public var gridColumns = 3
    /// Bumped by ⌘F; the search field takes focus.
    public var searchFocusRequests = 0
    public var leavingSoon: LeavingSoon { didSet { if leavingSoon != oldValue { recompute() } } }

    public private(set) var visible: [Capture] = []
    public private(set) var sections: [DaySection] = []
    public private(set) var apps: [AppGroup] = []
    public private(set) var counts = LibraryCounts()
    /// One observable slot per capture: a tile watches only its own, so a thumbnail arriving redraws that
    /// tile and not every tile on screen (as one shared dictionary did, many times a frame while scrolling).
    @ObservationIgnored private var thumbnailSlots: [UUID: ThumbnailSlot] = [:]

    @ObservationIgnored public let store: CaptureStore?
    @ObservationIgnored public let cache: ThumbnailCache
    @ObservationIgnored private let folder: @MainActor () -> URL
    @ObservationIgnored public var calendar = Calendar.current
    @ObservationIgnored public var now: () -> Date = Date.init
    /// Thumbnail decodes in flight (visible tiles and the rows around them).
    @ObservationIgnored private var loadTasks: [UUID: Task<ThumbBox, Never>] = [:]
    /// Thumbnails in memory, oldest first. Scrolling through 10,000 captures must not keep 10,000 of them:
    /// beyond `thumbnailMemoryLimit` the oldest go, and come back from the disk cache.
    @ObservationIgnored private var thumbnailOrder: [UUID] = []
    /// The fewest thumbnails kept, whatever the columns.
    public static let minimumThumbnails = 60
    /// Pixel size of one grid tile (the grid sets it from its layout and the screen's scale). Thumbnails
    /// are decoded at exactly this size: about 0.3–0.7 MB each, drawn without scaling.
    @ObservationIgnored public var tilePixelSize = CGSize(width: 640, height: 266)
    /// Rows loaded ahead above and below the tile that came on screen: about two screens.
    public static let prefetchRows = 10
    /// The grid's captures in display order, for loading ahead.
    @ObservationIgnored private var gridOrder: [Capture] = []
    @ObservationIgnored private var gridIndex: [UUID: Int] = [:]
    @ObservationIgnored private var observation: Task<Void, Never>?
    /// Index updates arrive in bursts (text recognition, naming: one write per capture). They are applied at
    /// most once per `reloadInterval`; the last rows win.
    public static var reloadInterval: Duration = .milliseconds(500)
    @ObservationIgnored private var pendingRows: [Capture]?
    @ObservationIgnored private var lastApplied: ContinuousClock.Instant?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    /// How often rows were applied (tests).
    @ObservationIgnored private(set) var appliedCount = 0
    /// What changed since the views last asked (`takeChanges`): some rows, or everything.
    public enum Changes: Equatable, Sendable {
        case rows(Set<UUID>)
        case all
    }
    @ObservationIgnored private var changes: Changes?
    @ObservationIgnored private var applying: Set<UUID>??
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Typing pause before a search runs (the benchmark sets it to zero to time the search itself).
    public static var searchDelay: Duration = .milliseconds(150)
    @ObservationIgnored private let log = Logger(subsystem: "pro.kappe.Kappe", category: "library")

    public init(store: CaptureStore?, cache: ThumbnailCache, folder: @escaping @MainActor () -> URL, leavingSoon: LeavingSoon) {
        self.store = store
        self.cache = cache
        self.folder = folder
        self.leavingSoon = leavingSoon
    }

    /// Display order of `visible` (grid: by day, newest first; list: the chosen sort).
    public var order: [UUID] { visible.map(\.id) }

    public func fileURL(for capture: Capture) -> URL {
        capture.fileURL(saveFolder: folder())
    }

    public func capture(_ id: UUID) -> Capture? { captureIndex[id] }

    /// The capture the detail pane shows: the selection's anchor, else its newest member.
    public var focused: Capture? {
        if let anchor = selection.anchor, selection.selected.contains(anchor), let c = capture(anchor) { return c }
        return visible.first { selection.selected.contains($0.id) }
    }

    /// The selected ids in display order.
    public var selectedIDs: [UUID] { order.filter { selection.selected.contains($0) } }

    // MARK: Live updates

    /// Starts observing the captures table; new, changed and deleted captures show at once.
    public func startObserving() {
        guard observation == nil, let store else {
            loaded = true
            return
        }
        observation = Task { [weak self] in
            do {
                for try await rows in store.observeLibrary() {
                    self?.receive(rows)
                }
            } catch {
                self?.log.error("Library observation ended: \(error.logSummary, privacy: .public)")
            }
        }
    }

    public func stopObserving() {
        observation?.cancel()
        observation = nil
        flushTask?.cancel()
        flushTask = nil
        pendingRows = nil
    }

    /// Rows from the observation: applied now when the last apply is `reloadInterval` ago, otherwise once
    /// that time is up, with the newest rows received by then.
    public func receive(_ rows: [Capture]) {
        pendingRows = rows
        guard flushTask == nil else { return }
        let wait = lastApplied.map { Self.reloadInterval - (ContinuousClock.now - $0) } ?? .zero
        guard wait > .zero else {
            flush()
            return
        }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.flushTask = nil
            self?.flush()
        }
    }

    private func flush() {
        guard let rows = pendingRows else { return }
        pendingRows = nil
        lastApplied = .now
        apply(rows)
    }

    /// The captures whose rows differ between two results with the same captures in the same order; nil when
    /// captures came, went or moved (then everything is redrawn).
    nonisolated static func changedRows(old: [Capture], new: [Capture]) -> Set<UUID>? {
        guard old.count == new.count else { return nil }
        var changed: Set<UUID> = []
        for (a, b) in zip(old, new) {
            guard a.id == b.id else { return nil }
            if a != b { changed.insert(b.id) }
        }
        return changed
    }

    /// What changed since the last call: the views redraw only those tiles and rows (`.all`: everything).
    public func takeChanges() -> Changes {
        defer { changes = nil }
        return changes ?? .all
    }

    /// New rows from the database (also used by tests).
    public func apply(_ rows: [Capture]) {
        appliedCount += 1
        applying = .some(Self.changedRows(old: captures, new: rows))
        // A capture whose file changed (edited later) gets a new thumbnail.
        let old = captureIndex
        let changed = rows.filter { row in
            old[row.id] != nil && (old[row.id]?.relativePath != row.relativePath || old[row.id]?.editedAt != row.editedAt)
        }.map(\.id)
        captures = rows
        captureIndex = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in changed where thumbnailSlots[id]?.image != nil { reloadThumbnail(id: id) }
        loaded = true
        // New text or captures may change the results.
        if !query.isEmpty { scheduleSearch(delay: .zero) }
        if case let .app(key) = filter, !rows.contains(where: { LibraryFilter.AppKey.of($0) == key }) {
            filter = .all
        }
        recompute()
    }

    /// Re-evaluates time-based values (Today, Leaving soon) when the day or settings change.
    public func refreshClock(leavingSoon rule: LeavingSoon) {
        if rule != leavingSoon { leavingSoon = rule } else { recompute() }
    }

    private func recompute() {
        // Record what this recompute changes, added to what the views have not taken yet.
        switch (changes, applying) {
        case let (.rows(before)?, .some(.some(now))): changes = .rows(before.union(now))
        case let (nil, .some(.some(now))): changes = .rows(now)
        default: changes = .all
        }
        applying = nil
        let rule = leavingSoon
        var filtered = captures.filter { filter.includes($0, leavingSoon: rule) }
        if askMode {
            // Ask looks at the whole library, in the order of the answer.
            let byID = Dictionary(captures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            filtered = (ask?.ids ?? []).compactMap { byID[$0] }
        } else if let hits = searchHits {
            let rank = Dictionary(hits.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            filtered = filtered.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        }
        sections = DayGrouping.sections(filtered, now: now(), calendar: calendar)
        gridOrder = sections.flatMap(\.captures)
        gridIndex = Dictionary(gridOrder.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        visible = orderedForCurrentMode(filtered)
        apps = AppGrouping.groups(captures)
        counts = LibraryCounts(captures, leavingSoon: rule)
        selection.keep(only: order)
        let ids = Set(captures.map(\.id))
        if thumbnailOrder.contains(where: { !ids.contains($0) }) {
            for id in thumbnailOrder where !ids.contains(id) { thumbnailSlots[id]?.image = nil }
            thumbnailOrder.removeAll { !ids.contains($0) }
        }
    }

    private func orderedForCurrentMode(_ filtered: [Capture]) -> [Capture] {
        if askMode { return filtered }   // the answer's order
        if isSearching, viewMode == .grid { return filtered }   // results: one grid, newest first
        switch viewMode {
        case .grid: return sections.flatMap(\.captures)
        case .list: return sort.sorted(filtered) { ShelfTitle.fallback(for: $0, calendar: calendar) }
        }
    }

    public func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        viewMode = mode
        detailOpen = mode == .grid
        recompute()
    }

    // MARK: Selection

    public func click(_ id: UUID, modifier: ShelfSelection.Modifier) {
        selection.click(id, modifier: modifier, order: order)
        lastMoved = id
    }

    /// ⌘A: one assignment (clicking through every id rebuilt `order` per item: slow with 10,000 captures).
    public func selectAll() {
        selection.selectAll(order)
    }

    /// Arrow keys. Shift extends from the anchor.
    public func move(_ direction: GridNavigation.Direction, columns: Int, extend: Bool) {
        let current = lastMoved.flatMap { selection.selected.contains($0) ? $0 : nil }
            ?? selection.anchor.flatMap { selection.selected.contains($0) ? $0 : nil } ?? selectedIDs.last
        let target: UUID?
        switch askMode ? .grid : viewMode {
        case .grid:
            let rows = isSearching || askMode ? [order] : sections.map { $0.captures.map(\.id) }
            target = GridNavigation.move(from: current, direction, sections: rows, columns: columns)
        case .list:
            let dir: GridNavigation.Direction = (direction == .up || direction == .left) ? .left : .right
            target = GridNavigation.move(from: current, dir, sections: [order], columns: 1)
        }
        guard let target else { return }
        // Shift keeps the anchor and selects the range up to the new item.
        selection.click(target, modifier: extend && selection.anchor != nil ? .shift : .none, order: order)
        lastMoved = target
    }

    /// The item the keyboard last moved to (scrolled into view by the views).
    public private(set) var lastMoved: UUID?

    // MARK: Search

    /// The hit for a capture in the current results (its text snippet, if the text matched).
    public func hit(for id: UUID) -> SearchHit? { hitIndex[id] }

    private func scheduleSearch(delay: Duration = LibraryModel.searchDelay) {
        searchTask?.cancel()
        let text = query
        guard FTSQuery.make(text) != nil else {
            if searchHits != nil {
                searchHits = nil
                recompute()
            }
            return
        }
        searchTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            let hits = (try? await self.store?.searchMatches(text)) ?? []
            guard !Task.isCancelled, self.query == text else { return }
            self.snippets = [:]
            self.snippetsRequested = []
            self.searchHits = hits
            self.recompute()
        }
    }

    /// Snippets of the current results, made for the tiles on screen (`loadSnippet`).
    public private(set) var snippets: [UUID: String] = [:]
    @ObservationIgnored private var snippetsRequested: Set<UUID> = []
    @ObservationIgnored private var snippetBatch: [UUID] = []
    @ObservationIgnored private var snippetTask: Task<Void, Never>?

    /// A result tile appeared: its snippet is made with the others that appear in the same moment.
    public func loadSnippet(for id: UUID) {
        guard let hit = hitIndex[id], hit.matchedText, !snippetsRequested.contains(id) else { return }
        snippetsRequested.insert(id)
        snippetBatch.append(id)
        guard snippetTask == nil else { return }
        snippetTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            let ids = self.snippetBatch, text = self.query
            self.snippetBatch = []
            self.snippetTask = nil
            guard let found = try? await self.store?.snippets(text, for: ids), self.query == text else { return }
            var updated = self.snippets
            for (id, snip) in found { updated[id] = snip }
            self.snippets = updated
        }
    }

    /// Waits for a pending search (tests).
    public func searchSettled() async { await searchTask?.value }

    /// The recognised text of a capture, if any.
    public func recognizedText(_ id: UUID) async -> String? {
        try? await store?.text(for: id)
    }

    // MARK: Thumbnails

    /// The capture's file changed (saved in the editor): its thumbnail is made again from the file.
    /// The old one stays on screen until the new one is ready.
    public func reloadThumbnail(id: UUID) {
        cache.invalidate(id: id)
        loadTasks.removeValue(forKey: id)?.cancel()
        guard let capture = capture(id) else { return }
        let cache = cache, source = fileURL(for: capture), size = tilePixelSize
        Task {
            let box = await Task.detached(priority: .userInitiated) { ThumbBox(cache.thumbnail(id: id, source: source, covering: size)) }.value
            if let image = box.image { keepThumbnail(image, for: id) }
        }
    }

    /// The capture's thumbnail when it is in memory. Reading it in a view's body makes that view follow
    /// this capture's thumbnail only.
    public func thumbnail(_ id: UUID) -> CGImage? { slot(id).image }

    private func slot(_ id: UUID) -> ThumbnailSlot {
        if let slot = thumbnailSlots[id] { return slot }
        let slot = ThumbnailSlot()
        thumbnailSlots[id] = slot
        return slot
    }

    /// A capture on screen: its thumbnail is decoded off the main thread, first in line; `thumbnail(_:)`
    /// has it when it is ready.
    public func loadThumbnail(for capture: Capture) {
        if thumbnailSlots[capture.id]?.image != nil {
            touch(capture.id)
        } else {
            load(capture, priority: .userInitiated)
        }
    }

    /// A grid tile came on screen: its thumbnail, then the rows around it (about two screens each way)
    /// ahead of the scroll. Loads for rows that are now far away are called off.
    public func tileAppeared(_ capture: Capture) {
        loadThumbnail(for: capture)
        guard let center = gridIndex[capture.id] else { return }
        let span = Self.prefetchRows * max(1, gridColumns)
        let lower = max(0, center - span), upper = min(gridOrder.count - 1, center + span)
        if lower <= upper {
            for i in lower...upper { load(gridOrder[i], priority: .utility) }
        }
        let wanted = (center - 2 * span)...(center + 2 * span)
        for (id, task) in loadTasks {
            guard let i = gridIndex[id], !wanted.contains(i) else { continue }
            task.cancel()
            loadTasks[id] = nil
        }
    }

    private func load(_ capture: Capture, priority: TaskPriority) {
        let id = capture.id
        guard thumbnailSlots[id]?.image == nil, loadTasks[id] == nil else { return }
        let cache = cache, source = fileURL(for: capture), size = tilePixelSize
        let task = Task.detached(priority: priority) { () -> ThumbBox in
            guard !Task.isCancelled else { return ThumbBox(nil) }
            return ThumbBox(cache.thumbnail(id: id, source: source, covering: size))
        }
        loadTasks[id] = task
        Task { [weak self] in
            let box = await task.value
            guard let self, self.loadTasks[id] == task else { return }   // called off meanwhile
            self.loadTasks[id] = nil
            if let image = box.image { self.keepThumbnail(image, for: id) }
        }
    }

    /// The most thumbnails kept: the rows on screen and those loaded ahead on both sides. Each costs twice
    /// its pixels (the image, and Core Animation's copy for the screen): a 629 × 393 px one about 2 MB.
    public var thumbnailMemoryLimit: Int { max(Self.minimumThumbnails, (2 * Self.prefetchRows + 8) * max(1, gridColumns)) }

    private func touch(_ id: UUID) {
        guard thumbnailOrder.last != id, let i = thumbnailOrder.lastIndex(of: id) else { return }
        thumbnailOrder.remove(at: i)
        thumbnailOrder.append(id)
    }

    private func keepThumbnail(_ image: CGImage, for id: UUID) {
        if let i = thumbnailOrder.firstIndex(of: id) { thumbnailOrder.remove(at: i) }
        thumbnailOrder.append(id)
        slot(id).image = image
        let limit = thumbnailMemoryLimit
        if thumbnailOrder.count > limit {
            let dropped = thumbnailOrder.prefix(thumbnailOrder.count - limit)
            for old in dropped { thumbnailSlots[old]?.image = nil }
            thumbnailOrder.removeFirst(dropped.count)
        }
    }

    /// The window closed: thumbnails leave memory and load again (from the disk cache) when it opens.
    public func releaseThumbnails() {
        for task in loadTasks.values { task.cancel() }
        loadTasks = [:]
        for id in thumbnailOrder { thumbnailSlots[id]?.image = nil }
        thumbnailOrder = []
    }

    /// Thumbnails in memory now (tests).
    public var thumbnailCount: Int { thumbnailOrder.count }

    // MARK: Actions (the observation brings the changes back)

    /// Also mirrored onto the files (pro.kappe.starred).
    public func setStarred(_ ids: [UUID], _ starred: Bool) async {
        for id in ids {
            do {
                try await store?.setStarred(id: id, starred)
                await store?.mirrorAttributes(id: id, folder: folder())
            } catch {
                log.error("Star failed for \(id, privacy: .public): \(error.logSummary, privacy: .public)")
            }
        }
    }

    public func toggleStar(_ id: UUID) async {
        guard let capture = capture(id) else { return }
        await setStarred([id], !capture.starred)
    }

    public func setNote(_ id: UUID, _ note: String) async {
        do {
            try await store?.setNote(id: id, note)
            await store?.mirrorAttributes(id: id, folder: folder())   // pro.kappe.note
        } catch {
            log.error("Saving note failed: \(error.logSummary, privacy: .public)")
        }
    }

    public func addToShelf(_ ids: [UUID]) async {
        for id in ids {
            do {
                try await store?.setOnShelf(id: id, true)
            } catch {
                log.error("Add to Shelf failed for \(id, privacy: .public): \(error.logSummary, privacy: .public)")
            }
        }
    }

    /// Same path as the Shelf: Trash, mark deleted, drop the thumbnail.
    @discardableResult
    public func delete(_ ids: [UUID]) async -> CaptureTrash.Failures {
        let targets = ids.compactMap { capture($0) }
        return await CaptureTrash.trash(targets, folder: folder(), store: store, cache: cache)
    }
}

/// A capture's thumbnail in memory (LibraryModel.thumbnail(_:)).
@MainActor
@Observable
final class ThumbnailSlot {
    var image: CGImage?
}
