// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG
// Debug builds only: a Release build has no benchmark code and reads no benchmark launch arguments
// (Debug/BenchmarkOff.swift). scripts/benchmark.sh builds and runs the Debug configuration.

import AppKit
import CoreText
import ImageIO
import KappeCapture
import KappeCore
import KappeEditor
import KappeLibrary
import KappeShelf
import OSLog
import UniformTypeIdentifiers

// Performance benchmark (Phase 13). Hidden: no menu item, no setting. It runs only when Kappe is launched
// with `-KappeBenchmarkRoot <folder> -KappeBenchmark generate|run|idle` (scripts/benchmark.sh does this),
// and then every file, cache, index and setting lives inside that folder (Paths.benchmarkRoot).
//   generate: a synthetic library of 10,000 captures with files, recognised text and notes; quits.
//   run:      measures against docs/02-architecture.md "Performance targets", writes results-<label>.json; quits.
//   idle:     starts normally and does nothing (the script samples CPU and memory from outside).

/// Timing hooks the benchmark listens to. Without a benchmark run there is no handler and nothing happens.
@MainActor
enum BenchmarkProbe {
    enum Event {
        /// The first display's overlay is on screen.
        case overlayVisible(Duration)
        /// Every display's overlay is on screen.
        case overlayAllVisible(Duration)
        case captureSaved(UUID)
        case clipboardWritten
        case libraryTileAppeared
        case editorDrew
    }

    static var handler: ((Event) -> Void)?

    static func fire(_ event: @autoclosure () -> Event) {
        guard let handler else { return }
        handler(event())
    }
}

@MainActor
enum Benchmark {
    static let log = Logger(subsystem: "pro.kappe.Kappe", category: "benchmark")
    static let libraryCount = 10_000

    static var mode: String? { argument("-KappeBenchmark") }

    /// A benchmark launch: nothing it shows may get in the user's way (they keep working meanwhile).
    nonisolated static let isActive = Paths.benchmarkRoot != nil

    /// Benchmark windows are drawn as usual but fully transparent and click-through, so they never cover
    /// or take clicks from what the user is doing. No-op in normal use.
    static func conceal(_ window: NSWindow?) {
        guard isActive, let window else { return }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
    }
    static var label: String { argument("-KappeBenchmarkLabel") ?? "run" }
    static var only: Set<String> { Set((argument("-KappeBenchmarkOnly") ?? "").split(separator: ",").map(String.init)) }

    private static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard Paths.benchmarkRoot != nil, let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Settings for every benchmark launch (its own defaults suite): onboarding done, no Apple Intelligence
    /// naming (it would name 10,000 synthetic captures), no cleanup, no sound.
    static func configure() {
        guard Paths.benchmarkRoot != nil else { return }
        let s = Settings.shared
        s.onboardingCompleted = true
        s.automaticNames = false
        s.cleanupEnabled = false
        s.playSound = false
        s.copyToClipboard = true
        s.showOnShelf = true
        s.recognizeText = true
        s.showInMenuBar = true
    }

    /// Called at the start of applicationDidFinishLaunching. True: the benchmark took over the launch.
    static func takesOverLaunch() -> Bool {
        guard Paths.benchmarkRoot != nil else { return false }
        configure()
        guard mode == "generate" else { return false }
        Task {
            await Generator.run()
            NSApp.terminate(nil)
        }
        return true
    }

    /// Called at the end of applicationDidFinishLaunching.
    static func startIfRequested() {
        guard mode == "run" else { return }
        Task {
            let runner = Runner()
            let results = await runner.run()
            write(results)
            NSApp.terminate(nil)
        }
    }

    private static func write(_ results: [String: Any]) {
        guard let root = Paths.benchmarkRoot else { return }
        let url = root.appendingPathComponent("results-\(label).json")
        do {
            let data = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url)
            log.notice("Benchmark results written to \(url.path, privacy: .public)")
        } catch {
            log.error("Benchmark results could not be written: \(error.logSummary, privacy: .public)")
        }
    }

    // MARK: Measuring helpers

    nonisolated static func ms(_ d: Duration) -> Double {
        (Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 * 1).rounded(toPlaces: 2)
    }

    /// Physical footprint (what Activity Monitor shows as Memory), in MB.
    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576).rounded(toPlaces: 1) : -1
    }

    /// When this process started (for launch to ready).
    nonisolated static func processStart() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    static func stats(_ samples: [Double]) -> [String: Any] {
        guard !samples.isEmpty else { return ["n": 0] }
        let sorted = samples.sorted()
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))] }
        return ["n": sorted.count, "median": pct(0.5).rounded(toPlaces: 2), "p90": pct(0.9).rounded(toPlaces: 2),
                "p95": pct(0.95).rounded(toPlaces: 2),
                "max": sorted.last!.rounded(toPlaces: 2), "min": sorted.first!.rounded(toPlaces: 2)]
    }
}

extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let f = pow(10.0, Double(places))
        return (self * f).rounded() / f
    }
}

// MARK: - Synthetic content

/// Reproducible random numbers (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum SyntheticContent {
    static let common = ["invoice", "total", "shipping", "order", "error", "build", "failed", "deploy", "settings", "account",
                         "profile", "dashboard", "revenue", "march", "april", "customer", "payment", "receipt", "meeting",
                         "calendar", "project", "design", "review", "commit", "branch", "release", "budget", "report",
                         "quarterly", "sales", "marketing", "analytics", "server", "request", "response", "timeout",
                         "database", "query", "the", "and", "for", "with", "from", "this", "your", "new", "open", "save"]
    static let syllables = ["ka", "pe", "lo", "ri", "tan", "mor", "vel", "sin", "dra", "qu", "ex", "ul", "bre", "fon", "gat",
                            "hil", "jo", "net", "pra", "sto", "tri", "vor", "wen", "zu", "cal", "dem", "fir", "gro"]
    /// About 3,000 words: the common ones plus made-up ones.
    static let vocabulary: [String] = {
        var rng = SeededRandom(7)
        var words = Set(common)
        while words.count < 3000 {
            let n = Int.random(in: 2...4, using: &rng)
            words.insert((0..<n).map { _ in syllables.randomElement(using: &rng)! }.joined())
        }
        return common + words.subtracting(common).sorted()
    }()

    static let apps: [(String, String)] = [
        // Invented apps: sample data never names a real product.
        ("Brannow", "pro.kappe.sample.brannow"), ("Fennick", "pro.kappe.sample.fennick"), ("Tovrin", "pro.kappe.sample.tovrin"),
        ("Skelda", "pro.kappe.sample.skelda"), ("Quellis", "pro.kappe.sample.quellis"), ("Morvane", "pro.kappe.sample.morvane"),
        ("Pellith", "pro.kappe.sample.pellith"), ("Darrowe", "pro.kappe.sample.darrowe"), ("Vintrel", "pro.kappe.sample.vintrel"),
        ("Lunesse", "pro.kappe.sample.lunesse"), ("Corvath", "pro.kappe.sample.corvath"), ("Olvarra", "pro.kappe.sample.olvarra"),
    ]

    /// Words weighted towards the common ones, like real screen text.
    static func text(words: Int, rng: inout SeededRandom) -> String {
        var out: [String] = []
        out.reserveCapacity(words)
        for i in 0..<words {
            let word = Double.random(in: 0..<1, using: &rng) < 0.3
                ? common.randomElement(using: &rng)!
                : vocabulary.randomElement(using: &rng)!
            out.append(word)
            if i % 9 == 8 { out.append("\n") }
        }
        return out.joined(separator: " ")
    }

    /// A screenshot-like image: background, a window with a sidebar, text-like bars. `lines`: real text
    /// drawn with Core Text (for text recognition), else bars only.
    static func image(width: Int, height: Int, seed: UInt64, lines: [String] = []) -> CGImage? {
        var rng = SeededRandom(seed)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        let hue = CGFloat(Double.random(in: 0..<1, using: &rng))
        ctx.setFillColor(NSColor(hue: hue, saturation: 0.25, brightness: 0.85, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let window = CGRect(x: w * 0.04, y: h * 0.04, width: w * 0.92, height: h * 0.92)
        ctx.setFillColor(CGColor(gray: 0.98, alpha: 1))
        ctx.fill(window)
        ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
        ctx.fill(CGRect(x: window.minX, y: window.minY, width: window.width * 0.22, height: window.height))
        ctx.setFillColor(NSColor(hue: hue, saturation: 0.6, brightness: 0.7, alpha: 1).cgColor)
        ctx.fill(CGRect(x: window.minX, y: window.maxY - h * 0.06, width: window.width, height: h * 0.06))
        if lines.isEmpty {
            ctx.setFillColor(CGColor(gray: 0.45, alpha: 1))
            var y = window.maxY - h * 0.12
            while y > window.minY + 20 {
                let length = window.width * 0.7 * CGFloat(Double.random(in: 0.3..<1, using: &rng))
                ctx.fill(CGRect(x: window.minX + window.width * 0.26, y: y, width: length, height: max(4, h * 0.012)))
                y -= max(10, h * 0.03)
            }
        } else {
            let font = CTFontCreateWithName("Helvetica" as CFString, max(12, h * 0.018), nil)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CGColor(gray: 0.1, alpha: 1)]
            var y = window.maxY - h * 0.12
            for line in lines {
                guard y > window.minY + 20 else { break }
                let ct = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attrs))
                ctx.textPosition = CGPoint(x: window.minX + window.width * 0.26, y: y)
                CTLineDraw(ct, ctx)
                y -= max(18, h * 0.03)
            }
        }
        return ctx.makeImage()
    }

    static func png(_ image: CGImage, scale: Double) -> Data? {
        try? ImageEncoder.data(for: image, format: .png, scale: scale)
    }
}

// MARK: - Generate

@MainActor
enum Generator {
    nonisolated static let sizes = [(1200, 760), (1600, 1000), (2880, 1800), (800, 600), (2200, 1300)]

    static func run() async {
        guard let store = AppServices.captureStore else { return }
        let folder = Settings.shared.saveFolder
        let started = ContinuousClock.now
        let count = Benchmark.libraryCount
        let fileStore = FileStore(folder: folder)
        // 10,000 captures, newest now, 45 per day on average (about 7 months).
        let now = Date()
        let spacing = 86_400.0 / 45

        struct Made: Sendable { let capture: Capture; let text: String; let note: String? }
        let made = await Task.detached(priority: .userInitiated) { () -> [Made] in
            final class Slots: @unchecked Sendable {   // each index written once, under the lock
                let lock = NSLock()
                var items: [Made?]
                init(_ n: Int) { items = Array(repeating: nil, count: n) }
            }
            let out = Slots(count)
            DispatchQueue.concurrentPerform(iterations: count) { i in
                var rng = SeededRandom(UInt64(i) &+ 1000)
                let (w, h) = sizes[i % sizes.count]
                let date = now.addingTimeInterval(-Double(i) * spacing - Double.random(in: 0..<60, using: &rng))
                guard let image = SyntheticContent.image(width: w, height: h, seed: UInt64(i)),
                      let data = SyntheticContent.png(image, scale: 2),
                      let rel = try? fileStore.write(data, fileExtension: "png", capturedAt: date) else { return }
                let app = SyntheticContent.apps[i % SyntheticContent.apps.count]
                let capture = Capture(fileName: (rel as NSString).lastPathComponent, relativePath: rel, createdAt: date,
                                      width: w, height: h, scale: 2, sourceAppName: app.0, sourceBundleId: app.1,
                                      starred: i % 50 == 0, onShelf: false)
                let text = SyntheticContent.text(words: Int.random(in: 60...200, using: &rng), rng: &rng)
                let note = i % 5 == 0 ? SyntheticContent.text(words: 30, rng: &rng) : nil
                out.lock.withLock { out.items[i] = Made(capture: capture, text: text, note: note) }
            }
            return out.items.compactMap { $0 }
        }.value
        Benchmark.log.notice("Generate: \(made.count) files in \(Benchmark.ms(ContinuousClock.now - started)) ms")

        for item in made {
            do {
                try await store.insert(item.capture)
                try await store.setRecognizedText(id: item.capture.id, item.text)
                if let note = item.note {
                    _ = try await NoteWriter.keep(text: note, capture: item.capture, saveFolder: folder, store: store, now: item.capture.createdAt)
                }
            } catch {
                Benchmark.log.error("Generate: \(error.logSummary, privacy: .public)")
            }
        }
        // Records every file's size and date, as a launch rescan would.
        _ = try? await FolderSync(store: store, folder: folder).fullRescan()
        Benchmark.log.notice("Generate: done in \(Benchmark.ms(ContinuousClock.now - started)) ms")
    }
}

// MARK: - Main-thread stall monitor

/// Pings the main queue every 2 ms from a background thread and records how long each ping waited:
/// any wait over 16 ms is a dropped frame's worth of main-thread work.
final class MainThreadMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [Double] = []
    private var running = false

    func start() {
        lock.withLock { running = true; waits = [] }
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let sent = ContinuousClock.now
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let waited = Benchmark.ms(ContinuousClock.now - sent)
                    self.lock.withLock { self.waits.append(waited) }
                    done.signal()
                }
                done.wait()
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    func stop() -> [Double] {
        lock.withLock {
            running = false
            return waits
        }
    }
}

// MARK: - Run

@MainActor
final class Runner {
    private var events: [(BenchmarkProbe.Event, ContinuousClock.Instant)] = []
    private var results: [String: Any] = [:]
    private let clock = ContinuousClock()

    func run() async -> [String: Any] {
        BenchmarkProbe.handler = { [weak self] event in self?.events.append((event, ContinuousClock.now)) }
        defer { BenchmarkProbe.handler = nil }
        results["label"] = Benchmark.label
        results["date"] = ISO8601DateFormatter().string(from: Date())
        results["machine"] = machine()
        results["load_average_at_start"] = Self.loadAverage()
        results["captures"] = (try? await AppServices.captureStore?.count()) ?? -1

        await launchToReady()
        try? await Task.sleep(for: .seconds(2))   // the text queue and the first thumbnails settle
        // -KappeBenchmarkOnly overlay,library,...: a part of the run, while working on one measure.
        let only = Benchmark.only
        func wanted(_ part: String) -> Bool { only.isEmpty || only.contains(part) }
        if wanted("overlay") { await overlay() }
        if wanted("capture") { await captureToSaved() }
        if wanted("library") { await library() }
        if wanted("search") { await search() }
        if wanted("shelf") { await shelfAndMenu() }
        if wanted("editor") { await editor() }
        if wanted("text") { await textRecognition() }
        // Memory with nothing on screen after all of the above.
        LibraryWindowController.shared.libraryWindow?.close()
        ShelfController.shared.hide()
        try? await Task.sleep(for: .seconds(20))
        results["memory_after_run_mb"] = Benchmark.footprintMB()
        return results
    }

    // MARK: Helpers

    private func mark() -> Int { events.count }

    /// Waits for the first event after `from` that matches; its time, or nil after the timeout.
    private func wait(after from: Int, timeout: Duration = .seconds(10),
                      _ match: (BenchmarkProbe.Event) -> Bool) async -> ContinuousClock.Instant? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let hit = events[from...].first(where: { match($0.0) }) { return hit.1 }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return nil
    }

    /// Polls `condition` every millisecond; the time it first held.
    private func until(timeout: Duration = .seconds(20), _ condition: () -> Bool) async -> ContinuousClock.Instant? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return ContinuousClock.now }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return nil
    }

    /// One trip through the main run loop: the frame for what changed before has been committed.
    private func nextTurn() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            RunLoop.main.perform(inModes: [.common]) { c.resume() }
        }
    }

    private func machine() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var brand = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let len = brand.firstIndex(of: 0) ?? brand.count
        let name = String(decoding: brand[..<len].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return "\(name), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB"
    }

    // MARK: Launch

    private func launchToReady() async {
        _ = await until(timeout: .seconds(120)) { LibraryServices.shared.readyAt != nil }
        if let start = Benchmark.processStart(), let ready = LibraryServices.shared.readyAt {
            results["launch_to_ready_ms"] = (ready.timeIntervalSince(start) * 1000).rounded(toPlaces: 1)
        }
        results["memory_at_ready_mb"] = Benchmark.footprintMB()
    }

    /// The 1, 5 and 15 minute load averages: other work on the Mac skews every timing.
    static func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        let n = getloadavg(&loads, 3)
        return n == 3 ? loads.map { $0.rounded(toPlaces: 2) } : []
    }

    // MARK: Overlay

    private func overlay() async {
        guard CGPreflightScreenCaptureAccess() else {
            results["overlay"] = "no Screen Recording permission"
            return
        }
        var samples: [Double] = [], all: [Double] = []
        results["overlay_load_average"] = Self.loadAverage()
        for _ in 0..<20 {
            let m = mark()
            CaptureCoordinator.shared.startRegionCapture(viaHotkey: true)
            _ = await wait(after: m) { if case .overlayAllVisible = $0 { true } else { false } }
            for (event, _) in events[m...] {
                if case let .overlayVisible(d) = event { samples.append(Benchmark.ms(d)) }
                if case let .overlayAllVisible(d) = event { all.append(Benchmark.ms(d)) }
            }
            try? await Task.sleep(for: .milliseconds(150))
            CaptureCoordinator.shared.benchmarkCancelOverlay()
            try? await Task.sleep(for: .milliseconds(250))
        }
        results["overlay_visible_ms"] = Benchmark.stats(samples)
        results["overlay_all_displays_visible_ms"] = Benchmark.stats(all)
        // After a quiet minute the hidden windows are swapped for fresh ones (OverlayWindowPool.trim): the
        // first overlay then makes their window-server surfaces again.
        var afterIdle: [Double] = []
        for _ in 0..<5 {
            OverlayWindowPool.shared.trim()
            try? await Task.sleep(for: .milliseconds(300))
            let m = mark()
            CaptureCoordinator.shared.startRegionCapture(viaHotkey: true)
            _ = await wait(after: m) { if case .overlayAllVisible = $0 { true } else { false } }
            for (event, _) in events[m...] {
                if case let .overlayVisible(d) = event { afterIdle.append(Benchmark.ms(d)) }
            }
            try? await Task.sleep(for: .milliseconds(150))
            CaptureCoordinator.shared.benchmarkCancelOverlay()
            try? await Task.sleep(for: .milliseconds(250))
        }
        results["overlay_visible_after_idle_ms"] = Benchmark.stats(afterIdle)
        OverlayWindowPool.shared.trim()
        try? await Task.sleep(for: .seconds(1))
        results["memory_after_overlay_trim_mb"] = Benchmark.footprintMB().rounded(toPlaces: 1)
        results["overlay_displays"] = NSScreen.screens.count
        results["memory_after_overlays_mb"] = Benchmark.footprintMB().rounded(toPlaces: 1)
    }

    // MARK: Capture

    private func captureToSaved() async {
        guard CGPreflightScreenCaptureAccess() else { return }
        var saved: [Double] = [], clipboard: [Double] = [], thumbnail: [Double] = []
        for _ in 0..<10 {
            let m = mark()
            CaptureCoordinator.shared.startRegionCapture(viaHotkey: true)
            guard await wait(after: m, { if case .overlayVisible = $0 { true } else { false } }) != nil else { continue }
            try? await Task.sleep(for: .milliseconds(200))
            let m2 = mark()
            let released = ContinuousClock.now
            CaptureCoordinator.shared.benchmarkCaptureRegion(CGRect(x: 200, y: 150, width: 800, height: 500))
            guard let savedAt = await wait(after: m2, { if case .captureSaved = $0 { true } else { false } }),
                  let hit = events[m2...].first(where: { if case .captureSaved = $0.0 { true } else { false } }),
                  case let .captureSaved(id) = hit.0 else { continue }
            saved.append(Benchmark.ms(savedAt - released))
            if let copied = await wait(after: m2, { if case .clipboardWritten = $0 { true } else { false } }) {
                clipboard.append(Benchmark.ms(copied - released))
            }
            let shelf = ShelfController.shared.model
            if let ready = await until(timeout: .seconds(5), { shelf.thumbnails[id] != nil }) {
                thumbnail.append(Benchmark.ms(ready - released))
            }
            try? await Task.sleep(for: .seconds(2.5))   // the toast goes away
        }
        results["capture_release_to_saved_ms"] = Benchmark.stats(saved)
        results["capture_release_to_clipboard_ms"] = Benchmark.stats(clipboard)
        results["capture_release_to_thumbnail_ms"] = Benchmark.stats(thumbnail)
        ShelfController.shared.hide()
    }

    // MARK: Library

    private func library() async {
        let controller = LibraryWindowController.shared
        var opens: [Double] = []
        for attempt in 0..<3 {
            let m = mark()
            let start = ContinuousClock.now
            controller.show()
            if attempt == 0 {
                // First open: the window, the 10,000 rows and the grid's first tiles.
                guard await wait(after: m, timeout: .seconds(20), { if case .libraryTileAppeared = $0 { true } else { false } }) != nil else {
                    results["library_open"] = "no tile appeared"
                    return
                }
            } else {
                // Reopened: the window and its grid are kept, so no tile appears anew; the window's first frame.
                _ = await until { controller.libraryWindow?.isVisible == true }
            }
            await nextTurn()
            opens.append(Benchmark.ms(ContinuousClock.now - start))
            if attempt == 0 { results["library_open_first_ms"] = opens[0] }
            try? await Task.sleep(for: .seconds(1.5))
            if attempt < 2 {
                controller.libraryWindow?.close()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        results["library_open_ms"] = Benchmark.stats(opens)
        results["memory_library_open_mb"] = Benchmark.footprintMB()
        await scroll()
    }

    private func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        var best: NSScrollView?
        var stack = [view]
        while let v = stack.popLast() {
            if let s = v as? NSScrollView, let doc = s.documentView,
               doc.frame.height > (best?.documentView?.frame.height ?? 0), s.frame.width > 300 {
                best = s
            }
            stack.append(contentsOf: v.subviews)
        }
        return best
    }

    private func scroll() async {
        guard let window = LibraryWindowController.shared.libraryWindow,
              let scroll = scrollView(in: window.contentView), scroll.documentView != nil else {
            results["library_scroll"] = "no scroll view found"
            return
        }
        // Fast: 200 pt a frame (12,000 pt a second, a new row every frame) through the whole library.
        results["scroll_load_average"] = Self.loadAverage()
        results["library_scroll"] = await scrollRun(scroll, in: window, step: 200, limit: .seconds(240))
        results["memory_after_scroll_mb"] = Benchmark.footprintMB()
        results["thumbnails_in_memory_after_scroll"] = LibraryWindowController.shared.model.thumbnailCount
        try? await Task.sleep(for: .seconds(3))
        results["memory_after_scroll_settled_mb"] = Benchmark.footprintMB()
        await scrollToTop(scroll)
        try? await Task.sleep(for: .seconds(2))
        // Normal: one screen a second, for 30 seconds.
        let screen = scroll.contentView.bounds.height
        results["library_scroll_normal"] = await scrollRun(scroll, in: window, step: (screen / 60).rounded(), limit: .seconds(30))
        await scrollToTop(scroll)
    }

    private func scrollToTop(_ scroll: NSScrollView) async {
        try? await Task.sleep(for: .seconds(2))
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Scrolls `step` points every 16 ms, laying out and drawing each step at once, and times each step.
    private func scrollRun(_ scroll: NSScrollView, in window: NSWindow, step: CGFloat, limit: Duration) async -> [String: Any] {
        let clip = scroll.contentView
        guard let doc = scroll.documentView else { return [:] }
        let monitor = MainThreadMonitor()
        monitor.start()
        var frames: [Double] = []
        let started = ContinuousClock.now
        var travelled: CGFloat = 0
        var offset: CGFloat = 0
        while ContinuousClock.now - started < limit {
            let maxOffset = doc.frame.height - clip.bounds.height
            guard offset < maxOffset else { break }
            offset = min(maxOffset, offset + step)
            let t = ContinuousClock.now
            let y = doc.isFlipped ? offset : doc.frame.height - clip.bounds.height - offset
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scroll.reflectScrolledClipView(clip)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            frames.append(Benchmark.ms(ContinuousClock.now - t))
            travelled += step
            try? await Task.sleep(for: .milliseconds(16))
        }
        let waits = monitor.stop()
        let over = frames.filter { $0 > 16 }.count
        return [
            "step_pt_per_frame": Int(step),
            "distance_pt": Int(travelled),
            "content_height_pt": Int(doc.frame.height),
            "frames": frames.count,
            "frame_work_ms": Benchmark.stats(frames),
            "frames_over_16ms": over,
            "frames_over_16ms_percent": frames.isEmpty ? 0 : (Double(over) / Double(frames.count) * 100).rounded(toPlaces: 1),
            "main_thread_wait_ms": Benchmark.stats(waits),
            "stalls_over_16ms": waits.filter { $0 > 16 }.count,
            "seconds": Benchmark.ms(ContinuousClock.now - started) / 1000,
        ]
    }

    // MARK: Search

    private func search() async {
        let model = LibraryWindowController.shared.model
        let store = AppServices.captureStore
        let queries = ["one character": "i", "one word": "invoice", "three words": "invoice shipping total", "prefix": "dashbo"]
        let typing = LibraryModel.searchDelay
        LibraryModel.searchDelay = .zero
        defer { LibraryModel.searchDelay = typing }
        var out: [String: Any] = [:]
        for (name, query) in queries {
            var ui: [Double] = [], db: [Double] = []
            var hits = 0
            for _ in 0..<10 {
                model.query = ""
                await model.searchSettled()
                await nextTurn()
                let start = ContinuousClock.now
                model.query = query
                await model.searchSettled()
                await nextTurn()
                ui.append(Benchmark.ms(ContinuousClock.now - start))
                let dbStart = ContinuousClock.now
                hits = (try? await store?.searchMatches(query))?.count ?? -1
                db.append(Benchmark.ms(ContinuousClock.now - dbStart))
            }
            out[name] = ["query": query, "hits": hits, "results_shown_ms": Benchmark.stats(ui), "index_query_ms": Benchmark.stats(db)] as [String: Any]
        }
        model.query = ""
        await model.searchSettled()
        results["search"] = out
    }

    // MARK: Shelf and menu panel

    private func shelfAndMenu() async {
        guard let store = AppServices.captureStore else { return }
        LibraryWindowController.shared.libraryWindow?.close()
        let shelf = ShelfController.shared
        shelf.hide()
        try? await store.clearShelf()
        let newest = (try? await store.recent(limit: 50)) ?? []
        for capture in newest {
            try? await store.setOnShelf(id: capture.id, true)
            ThumbnailCache.shared.invalidate(id: capture.id)   // no thumbnail on disk: the slow case
        }
        let start = ContinuousClock.now
        shelf.show()
        let visible = await until { shelf.isVisible }
        await nextTurn()
        let shown = ContinuousClock.now
        let all = await until(timeout: .seconds(30)) { newest.allSatisfy { shelf.model.thumbnails[$0.id] != nil } }
        results["shelf_50"] = [
            "visible_ms": visible.map { Benchmark.ms($0 - start) } ?? -1,
            "first_frame_ms": Benchmark.ms(shown - start),
            "all_thumbnails_ms": all.map { Benchmark.ms($0 - start) } ?? -1,
            "memory_mb": Benchmark.footprintMB(),
        ] as [String: Any]
        shelf.hide()
        try? await Task.sleep(for: .milliseconds(300))

        let menu = MenuPanelController.shared
        var opens: [Double] = []
        for _ in 0..<5 {
            let t = ContinuousClock.now
            menu.open()
            await nextTurn()
            opens.append(Benchmark.ms(ContinuousClock.now - t))
            try? await Task.sleep(for: .milliseconds(300))
            menu.close()
            try? await Task.sleep(for: .milliseconds(300))
        }
        results["menu_panel_open_ms"] = ["first": opens.first ?? -1, "later": Benchmark.stats(Array(opens.dropFirst()))] as [String: Any]
        try? await store.clearShelf()
        await shelf.model.reload()
    }

    // MARK: Editor

    private func editor() async {
        guard let store = AppServices.captureStore else { return }
        let saver = CaptureSaver(fileStore: FileStore(folder: Settings.shared.saveFolder), captureStore: store)
        let lines = (0..<60).map { i -> String in
            var rng = SeededRandom(UInt64(9000 + i))
            return SyntheticContent.text(words: 12, rng: &rng).replacingOccurrences(of: "\n", with: "")
        }
        guard let image = SyntheticContent.image(width: 5120, height: 2880, seed: 5120, lines: lines),
              let open = try? await saver.save(FrozenImage(image), scale: 2, format: .png, source: nil, capturedAt: Date(), onShelf: false),
              let render = try? await saver.save(FrozenImage(image), scale: 2, format: .png, source: nil, capturedAt: Date().addingTimeInterval(1), onShelf: false)
        else {
            results["editor"] = "could not make the 5K capture"
            return
        }
        // Open: from the call to the canvas's first drawing of the image.
        var opens: [Double] = []
        for _ in 0..<3 {
            let m = mark()
            let start = ContinuousClock.now
            EditorServices.open(open.capture.id)
            guard await wait(after: m, timeout: .seconds(20), { if case .editorDrew = $0 { true } else { false } }) != nil else { break }
            await nextTurn()
            opens.append(Benchmark.ms(ContinuousClock.now - start))
            try? await Task.sleep(for: .seconds(1.5))
            EditorWindowController.open[open.capture.id]?.window.close()
            try? await Task.sleep(for: .milliseconds(500))
        }
        results["editor_open_5k_ms"] = Benchmark.stats(opens)

        // Save: crop, a strong blur and 20 objects, rendered at 5K and written (what Done does).
        let storage = EditStorage.default
        let file = render.fileURL
        guard let original = EditStorage.loadImage(file) else { return }
        var annotations: [Annotation] = [
            Annotation(kind: .blur, start: CGPoint(x: 300, y: 200), end: CGPoint(x: 1500, y: 900), strength: .strong),
        ]
        let kinds: [Annotation.Kind] = [.arrow, .rectangle, .ellipse, .text, .highlighter, .step, .line, .pixelate]
        for i in 0..<20 {
            let kind = kinds[i % kinds.count]
            let x = Double(120 + (i % 5) * 420), y = Double(120 + (i / 5) * 300)
            annotations.append(Annotation(kind: kind, start: CGPoint(x: x, y: y), end: CGPoint(x: x + 260, y: y + 160),
                                          text: kind == .text ? "Note \(i)" : nil, number: kind == .step ? i + 1 : nil,
                                          strength: kind == .pixelate ? .medium : nil))
        }
        let document = EditDocument(imageWidth: 2560, imageHeight: 1440, scale: 2, annotations: annotations,
                                    crop: PixelRect(x: 200, y: 160, width: 4400, height: 2500))
        var saves: [Double] = []
        for _ in 0..<5 {
            let id = render.capture.id
            let start = ContinuousClock.now
            let ok = await Task.detached(priority: .userInitiated) { (try? storage.save(document, id: id, file: file, original: original)) != nil }.value
            if ok { saves.append(Benchmark.ms(ContinuousClock.now - start)) }
        }
        results["editor_save_5k_crop_blur_20_objects_ms"] = Benchmark.stats(saves)
    }

    // MARK: Text recognition

    private func textRecognition() async {
        guard let store = AppServices.captureStore else { return }
        let folder = Settings.shared.saveFolder
        let fileStore = FileStore(folder: folder)
        let count = 60
        // Screenshots with real text, written first, then indexed as pending.
        let made: [Capture] = await Task.detached(priority: .userInitiated) { () -> [Capture] in
            (0..<count).compactMap { i -> Capture? in
                var rng = SeededRandom(UInt64(20_000 + i))
                let lines = (0..<36).map { _ in SyntheticContent.text(words: 10, rng: &rng).replacingOccurrences(of: "\n", with: "") }
                let date = Date().addingTimeInterval(Double(i))
                guard let image = SyntheticContent.image(width: 2880, height: 1800, seed: UInt64(20_000 + i), lines: lines),
                      let data = SyntheticContent.png(image, scale: 2),
                      let rel = try? fileStore.write(data, fileExtension: "png", capturedAt: date) else { return nil }
                return Capture(fileName: (rel as NSString).lastPathComponent, relativePath: rel, createdAt: date,
                               width: 2880, height: 1800, scale: 2, sourceAppName: "Brannow", sourceBundleId: "pro.kappe.sample.brannow", onShelf: false)
            }
        }.value
        // Let the folder sync see the new files first, so the insert is the last word on each row.
        try? await Task.sleep(for: .seconds(3))
        for capture in made { try? await store.insert(capture) }
        let before = Benchmark.footprintMB()
        var peak = before
        let start = ContinuousClock.now
        LibraryServices.shared.captureSaved()
        var pending = true
        while pending, ContinuousClock.now - start < .seconds(600) {
            try? await Task.sleep(for: .milliseconds(100))
            peak = max(peak, Benchmark.footprintMB())
            pending = (try? await store.nextPendingText()) != nil
        }
        let seconds = Benchmark.ms(ContinuousClock.now - start) / 1000
        results["text_recognition"] = [
            "captures": made.count,
            "seconds": seconds.rounded(toPlaces: 1),
            "per_minute": (Double(made.count) / max(seconds, 0.001) * 60).rounded(toPlaces: 1),
            "memory_before_mb": before,
            "memory_peak_mb": peak,
        ] as [String: Any]
    }
}

#endif
