// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import GRDB
import ImageIO
import KappeCore
@testable import KappeMCP
import Testing
import UniformTypeIdentifiers

/// A test index with captures and their files, and its own defaults domain for the switches.
private struct Fixture {
    let dir: URL
    let index: URL
    let suite: String
    let tools: KappeTools
    let recent: Capture, starred: Capture, deleted: Capture, missing: Capture

    init() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-mcp-\(UUID().uuidString)", isDirectory: true)
        let library = dir.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        index = dir.appendingPathComponent("index.sqlite")
        suite = "pro.kappe.test.\(UUID().uuidString)"
        UserDefaults(suiteName: suite)!.set(library.path, forKey: Settings.Key.saveFolderPath)

        let base = Date(timeIntervalSince1970: 1_796_637_932)   // 2026-12-07 11:05:32 +01:00
        recent = Capture(fileName: "a.png", relativePath: "a.png", createdAt: base, width: 2880, height: 1800, scale: 2,
                         sourceAppName: "Fennick", title: "Checkout flow, step 3", note: "Total is wrong")
        starred = Capture(fileName: "b.png", relativePath: "b.png", createdAt: base.addingTimeInterval(-60), width: 800, height: 500,
                          scale: 1, sourceAppName: "Brannow", starred: true)
        deleted = Capture(fileName: "c.png", relativePath: "c.png", createdAt: base.addingTimeInterval(60), width: 10, height: 10,
                          scale: 1, title: "Gone", deletedAt: base)
        missing = Capture(fileName: "d.png", relativePath: "d.png", createdAt: base.addingTimeInterval(-120), width: 10, height: 10,
                          scale: 1, title: "No file")
        try Self.png(width: 2880, height: 1800).write(to: library.appendingPathComponent("a.png"))
        try Self.png(width: 800, height: 500).write(to: library.appendingPathComponent("b.png"))
        do {
            let store = CaptureStore(database: try IndexDatabase(url: index))
            for c in [recent, starred, deleted, missing] { try await store.insert(c) }
            try await store.setRecognizedText(id: recent.id, "Shipping address Continue to payment Résumé")
        }
        tools = KappeTools(environment: .init(indexURL: index, defaultsSuite: suite, timeZone: TimeZone(secondsFromGMT: 3600)!))
    }

    func set(recent: Bool = true, search: Bool = true, starred: Bool = true) {
        let d = UserDefaults(suiteName: suite)!
        d.set(recent, forKey: Settings.Key.claudeReadsRecent)
        d.set(search, forKey: Settings.Key.claudeReadsTextSearch)
        d.set(starred, forKey: Settings.Key.claudeReadsStarred)
    }

    static func png(width: Int, height: Int) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ImageDownscale.pngData(ctx.makeImage()!)!
    }
}

private func texts(_ result: ToolResult) -> [String] {
    result.content.compactMap { if case let .text(text) = $0 { text } else { nil } }
}

private func images(_ result: ToolResult) -> [Data] {
    result.content.compactMap { if case let .image(data, _) = $0 { Data(base64Encoded: data) } else { nil } }
}

@Suite struct InputValidationTests {
    @Test func limitBounds() throws {
        let args = ToolArguments(["limit": .int(20), "low": .int(0), "high": .int(21), "float": .double(5), "half": .double(5.5),
                                  "text": .string("7"), "word": .string("many"), "none": .null])
        #expect(try args.int("limit", default: 5, in: 1...20) == 20)
        #expect(try args.int("absent", default: 5, in: 1...20) == 5)
        #expect(try args.int("none", default: 5, in: 1...20) == 5)
        #expect(try args.int("float", default: 1, in: 1...20) == 5)
        #expect(try args.int("text", default: 1, in: 1...20) == 7)
        for bad in ["low", "high", "half", "word"] {
            #expect(throws: MCPError.invalidParams("\(bad) must be a whole number from 1 to 20.")) {
                try args.int(bad, default: 5, in: 1...20)
            }
        }
    }

    @Test func maxEdgeBoundsAndIdsAndDates() throws {
        let args = ToolArguments(["max_edge": .int(99), "id": .string("nope"), "since": .string("2026-12-07T11:05:00+01:00"),
                                  "day": .string("2026-12-07"), "bad": .string("yesterday")])
        #expect(throws: MCPError.invalidParams("max_edge must be a whole number from 100 to 4096.")) {
            try args.int("max_edge", default: KappeTools.maxEdgeDefault, in: KappeTools.maxEdgeRange)
        }
        #expect(KappeTools.maxEdgeDefault == 1568)
        #expect(throws: MCPError.self) { try args.id() }
        #expect(throws: MCPError.invalidParams("query is required.")) { try args.string("query") }
        #expect(try args.date("since") == Date(timeIntervalSince1970: 1_796_637_900))
        let utc = TimeZone(identifier: "UTC")!
        #expect(try args.date("day", timeZone: utc) == Date(timeIntervalSince1970: 1_796_601_600))
        #expect(throws: MCPError.self) { try args.date("bad") }
    }

    @Test func catalogHasTheSevenTools() {
        #expect(KappeTools.catalog.map(\.name) == ["list_recent", "get_screenshot", "get_latest", "search", "list_starred", "list_notes", "get_note"])
        #expect(KappeTools.catalog.allSatisfy { $0.annotations.readOnlyHint == true })
    }
}

@Suite struct FormattingTests {
    @Test func metadataBlock() {
        let c = Capture(id: UUID(uuidString: "6F1C2D3E-1111-4222-8333-944455566677")!, fileName: "Kappe 2026-12-07 at 11.05.32.png",
                        relativePath: "x", createdAt: Date(timeIntervalSince1970: 1_796_637_932), width: 2880, height: 1800, scale: 2,
                        sourceAppName: "Fennick", title: "Checkout flow, step 3", note: "Total\nis wrong", starred: true)
        #expect(CaptureFormatter.metadata(c, timeZone: TimeZone(secondsFromGMT: 3600)!) == """
        id: 6f1c2d3e-1111-4222-8333-944455566677
        time: 2026-12-07T11:05:32+01:00
        app: Fennick
        window title: Checkout flow, step 3
        title: Checkout flow, step 3
        size: 2880 × 1800 px (1440 × 900 pt at 2x)
        starred: yes
        note: Total is wrong
        """)
        let bare = Capture(fileName: "Kappe 2026-12-07 at 11.05.32.png", relativePath: "x", createdAt: Date(timeIntervalSince1970: 0),
                           width: 800, height: 500, scale: 1)
        let text = CaptureFormatter.metadata(bare, timeZone: TimeZone(identifier: "UTC")!)
        #expect(text.contains("title: Kappe 2026-12-07 at 11.05.32\n"))
        #expect(text.contains("size: 800 × 500 px\n"))
        #expect(!text.contains("app:") && !text.contains("window title:") && !text.contains("note:"))
        var named = bare
        named.aiTitle = "Checkout form with saved card"
        named.aiDescription = "A checkout form.\nIt shows a saved card."
        let ai = CaptureFormatter.metadata(named, timeZone: TimeZone(identifier: "UTC")!)
        #expect(ai.contains("title: Checkout form with saved card\nai title: Checkout form with saved card\nai description: A checkout form. It shows a saved card.\nsize:"))
        #expect(!text.contains("ai title:") && !text.contains("ai description:"))
        #expect(CaptureFormatter.snippet("…the \u{1}Total\u{2} is\nwrong") == "…the **Total** is wrong")
    }
}

@Suite struct ReadOnlyIndexTests {
    @Test func opensReadOnlyAndRefusesWrites() async throws {
        let f = try await Fixture()
        let db = try IndexDatabase(readOnly: f.index)
        let store = CaptureStore(database: db)
        #expect(try await store.recent(limit: 10).map(\.id) == [f.recent.id, f.starred.id, f.missing.id])
        await #expect(throws: (any Error).self) {
            try await db.writer.write { try $0.execute(sql: "DELETE FROM captures") }
        }
        #expect(try await store.count() == 3)
        #expect(throws: IndexDatabase.ReadOnlyError.missing(f.dir.appendingPathComponent("none.sqlite").path)) {
            try IndexDatabase(readOnly: f.dir.appendingPathComponent("none.sqlite"))
        }
    }

    @Test func missingIndexIsAPlainError() async throws {
        let tools = KappeTools(environment: .init(indexURL: URL(fileURLWithPath: "/nonexistent/index.sqlite"), defaultsSuite: "pro.kappe.test.none"))
        await #expect(throws: MCPError.internalError("Kappe's library index was not found. Open Kappe once to create it.")) {
            try await tools.call("list_recent", arguments: nil)
        }
    }
}

@Suite struct ToolTests {
    @Test func listsLeaveOutDeletedCaptures() async throws {
        let f = try await Fixture()
        let recent = texts(try await f.tools.call("list_recent", arguments: ["limit": .int(10)])).joined()
        #expect(recent.hasPrefix("3 captures, newest first:"))
        #expect(recent.contains(Capture.key(f.recent.id)) && !recent.contains(Capture.key(f.deleted.id)))
        let since = texts(try await f.tools.call("list_recent", arguments: ["since": .string("2026-12-07T11:05:00+01:00")])).joined()
        #expect(since.hasPrefix("1 capture:"))
        let starred = texts(try await f.tools.call("list_starred", arguments: nil)).joined()
        #expect(starred.hasPrefix("1 starred capture:") && starred.contains(Capture.key(f.starred.id)))
    }

    @Test func screenshotIsADownscaledPNGWithMetadata() async throws {
        let f = try await Fixture()
        let result = try await f.tools.call("get_screenshot", arguments: ["id": .string(f.recent.id.uuidString)])
        let png = try #require(images(result).first)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 1568 && props[kCGImagePropertyPixelHeight] as? Int == 980)
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        let meta = texts(result).joined()
        #expect(meta.contains("window title: Checkout flow, step 3") && meta.contains("image: 1568 × 980 px (downscaled)"))
        let small = try await f.tools.call("get_screenshot", arguments: ["id": .string(f.recent.id.uuidString), "max_edge": .int(400)])
        #expect(texts(small).joined().contains("image: 400 × 250 px"))
        await #expect(throws: MCPError.self) {
            try await f.tools.call("get_screenshot", arguments: ["id": .string(f.deleted.id.uuidString)])
        }
    }

    @Test func missingFilesAreSkippedWithANote() async throws {
        let f = try await Fixture()
        let one = try await f.tools.call("get_screenshot", arguments: ["id": .string(f.missing.id.uuidString)])
        #expect(images(one).isEmpty)
        #expect(texts(one).joined().hasPrefix("Skipped \(Capture.key(f.missing.id)): its file d.png is missing"))
        let latest = try await f.tools.call("get_latest", arguments: ["count": .int(5)])
        #expect(images(latest).count == 2)
        #expect(texts(latest).last?.hasPrefix("Skipped \(Capture.key(f.missing.id))") == true)
    }

    @Test func searchUsesTheLibraryQuery() async throws {
        let f = try await Fixture()
        let hit = texts(try await f.tools.call("search", arguments: ["query": .string("contin")])).joined()
        #expect(hit.hasPrefix("1 capture matches “contin”:"))
        #expect(hit.contains("match: ") && hit.contains("**Continue**"))
        let accents = texts(try await f.tools.call("search", arguments: ["query": .string("resume")])).joined()
        #expect(accents.contains(Capture.key(f.recent.id)))
        let meta = texts(try await f.tools.call("search", arguments: ["query": .string("brannow")])).joined()
        #expect(meta.contains("match: title, note, app, file name or AI description"))
        let none = texts(try await f.tools.call("search", arguments: ["query": .string("gone")])).joined()
        #expect(none == "No captures match “gone”.")   // the deleted capture is never returned
    }

    @Test func switchesOffHideTheirData() async throws {
        let f = try await Fixture()
        f.set(recent: false)
        #expect(texts(try await f.tools.call("list_recent", arguments: nil)) == [ReadSwitches.recentOff])
        #expect(texts(try await f.tools.call("get_latest", arguments: nil)) == [ReadSwitches.recentOff])
        // Search is still on, so an id can still be opened.
        #expect(images(try await f.tools.call("get_screenshot", arguments: ["id": .string(f.recent.id.uuidString)])).count == 1)

        f.set(recent: false, search: false)
        #expect(texts(try await f.tools.call("search", arguments: ["query": .string("continue")])) == [ReadSwitches.searchOff])
        #expect(texts(try await f.tools.call("get_screenshot", arguments: ["id": .string(f.recent.id.uuidString)])) == [ReadSwitches.onlyStarred])
        #expect(images(try await f.tools.call("get_screenshot", arguments: ["id": .string(f.starred.id.uuidString)])).count == 1)

        f.set(recent: true, search: true, starred: false)
        #expect(texts(try await f.tools.call("list_starred", arguments: nil)) == [ReadSwitches.starredOff])

        f.set(recent: false, search: false, starred: false)
        #expect(texts(try await f.tools.call("get_screenshot", arguments: ["id": .string(f.starred.id.uuidString)])) == [ReadSwitches.allOff])
        // Bad input is still reported as such.
        await #expect(throws: MCPError.self) { try await f.tools.call("list_recent", arguments: ["limit": .int(0)]) }
    }
}

/// Launches the built kappe-mcp and talks to it over stdio, as Claude Code does.
@Suite struct EndToEndTests {
    static var executable: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/debug/kappe-mcp")
    }

    /// A running kappe-mcp: every line it writes, parsed, with the lines that were not JSON counted.
    final class Connector {
        let process = Process()
        private let input = Pipe(), output = Pipe(), errors = Pipe()
        private var buffer = Data()
        private(set) var messages: [[String: Any]] = []
        private(set) var nonJSONLines = 0

        init(arguments: [String] = []) throws {
            process.executableURL = EndToEndTests.executable
            process.arguments = arguments
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            try process.run()
        }

        deinit { if process.isRunning { process.terminate() } }

        func send(_ line: String) { input.fileHandleForWriting.write(Data((line + "\n").utf8)) }

        /// Reads until `done` says so or stdout closes (20 s at most).
        func read(until done: ([[String: Any]]) -> Bool) {
            let deadline = Date().addingTimeInterval(20)
            while !done(messages), Date() < deadline {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                        messages.append(message)
                    } else {
                        nonJSONLines += 1
                    }
                }
            }
        }

        /// Closes stdin and reads what is left until kappe-mcp exits.
        func finish() -> Int32 {
            input.fileHandleForWriting.closeFile()
            read { _ in false }
            process.waitUntilExit()
            return process.terminationStatus
        }

        func reply(_ id: Int) -> [String: Any]? { messages.first { ($0["id"] as? Int) == id } }
        func has(_ id: Int) -> Bool { reply(id) != nil }
    }

    @Test(.timeLimit(.minutes(1))) func initializeAndListTools() async throws {
        let exe = Self.executable
        try #require(FileManager.default.isExecutableFile(atPath: exe.path), "kappe-mcp not built at \(exe.path)")
        let c = try Connector()
        c.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"kappe-test","version":"1"}}}"#)
        c.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        c.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        c.read { _ in c.has(1) && c.has(2) }
        #expect(c.finish() == 0)

        let result = try #require(c.reply(1)?["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        let server = try #require(result["serverInfo"] as? [String: Any])
        #expect(server["name"] as? String == "kappe")
        let tools = try #require((c.reply(2)?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["list_recent", "get_screenshot", "get_latest", "search", "list_starred", "list_notes", "get_note"])
        let screenshot = try #require(tools.first { $0["name"] as? String == "get_screenshot" })
        let schema = try #require(screenshot["inputSchema"] as? [String: Any])
        #expect((schema["required"] as? [String]) == ["id"])
        #expect(schema["additionalProperties"] as? Bool == false)
        let annotations = try #require(screenshot["annotations"] as? [String: Any])
        #expect(annotations["readOnlyHint"] as? Bool == true && annotations["idempotentHint"] as? Bool == true)
        #expect(annotations["destructiveHint"] as? Bool == false && annotations["openWorldHint"] as? Bool == false)
        // Exactly the two replies: the notification got none.
        #expect(c.messages.count == 2 && c.nonJSONLines == 0)
    }

    /// get_latest on a test index (the benchmark root: never the user's library), ping, an unknown method,
    /// a malformed line and a notification, in one session.
    @Test(.timeLimit(.minutes(1))) func callsPingAndErrors() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-mcp-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("Library", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let capture = Capture(fileName: "e2e.png", relativePath: "e2e.png", createdAt: Date(), width: 3000, height: 2000, scale: 2,
                              sourceAppName: "Fennick", title: "End to end")
        try Fixture.png(width: 3000, height: 2000).write(to: library.appendingPathComponent("e2e.png"))
        do {
            let store = CaptureStore(database: try IndexDatabase(url: support.appendingPathComponent("index.sqlite")))
            try await store.insert(capture)
        }

        let c = try Connector(arguments: ["-KappeBenchmarkRoot", root.path])
        c.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"kappe-test","version":"1"}}}"#)
        c.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        c.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_latest","arguments":{"count":1}}}"#)
        c.send(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)
        c.send(#"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#)
        c.send(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_latest""#)   // cut off
        c.send(#"{"jsonrpc":"2.0","method":"notifications/unknown","params":{}}"#)
        c.send(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"get_latest","arguments":{"count":9}}}"#)
        c.read { messages in [1, 2, 3, 4, 6].allSatisfy(c.has) && messages.count >= 6 }
        #expect(c.finish() == 0)

        // tools/call get_latest: the PNG (downscaled to 1568) and its metadata, no isError.
        let result = try #require(c.reply(2)?["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.count == 2 && result["isError"] == nil)
        let image = content[0]
        #expect(image["type"] as? String == "image" && image["mimeType"] as? String == "image/png")
        let png = try #require((image["data"] as? String).flatMap { Data(base64Encoded: $0) })
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 1568)
        #expect(content[1]["type"] as? String == "text")
        #expect((content[1]["text"] as? String)?.contains("window title: End to end") == true)

        // ping: an empty result.
        #expect((c.reply(3)?["result"] as? [String: Any])?.isEmpty == true)
        // Unknown method: -32601.
        let unknown = try #require(c.reply(4)?["error"] as? [String: Any])
        #expect(unknown["code"] as? Int == -32601)
        #expect(unknown["message"] as? String == "Method not found: Unknown method: resources/list")
        // The malformed line: -32700 with a null id.
        let parse = try #require(c.messages.first { ($0["error"] as? [String: Any])?["code"] as? Int == -32700 })
        #expect(parse["id"] is NSNull)
        // Bad arguments: -32602 with the tool's own message.
        let invalid = try #require(c.reply(6)?["error"] as? [String: Any])
        #expect(invalid["code"] as? Int == -32602)
        #expect(invalid["message"] as? String == "Invalid params: count must be a whole number from 1 to 5.")
        // Six replies (initialize, call, ping, unknown, parse error, bad call): the notifications got none.
        #expect(c.messages.count == 6 && c.nonJSONLines == 0)
    }
}

/// The exact initialize request Claude Code 2.1.331 sends (its protocol version and client info, taken from
/// the installed CLI), and the reply it expects.
@Suite struct ClaudeCodeHandshakeTests {
    static let claudeCodeInitialize = #"{"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{"roots":{},"elicitation":{}},"clientInfo":{"name":"claude-code","title":"Claude Code","description":"Anthropic's agentic coding tool","websiteUrl":"https://claude.com/claude-code","version":"2.1.331"}},"jsonrpc":"2.0","id":0}"#

    @Test func replyShape() async throws {
        let session = MCPSession(tools: KappeTools())
        let line = try #require(await session.reply(to: Self.claudeCodeInitialize))
        #expect(!line.contains("\n"))
        #expect(!line.contains("\\/"))   // slashes are not escaped
        let reply = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(Set(reply.keys) == ["jsonrpc", "id", "result"])
        #expect(reply["jsonrpc"] as? String == "2.0" && reply["id"] as? Int == 0)
        let result = try #require(reply["result"] as? [String: Any])
        #expect(Set(result.keys) == ["protocolVersion", "capabilities", "serverInfo", "instructions"])
        #expect(result["protocolVersion"] as? String == "2025-11-25")
        #expect(result["capabilities"] as? [String: [String: Bool]] == ["tools": ["listChanged": false]])
        let info = try #require(result["serverInfo"] as? [String: String])
        #expect(info["name"] == "kappe" && info["title"] == "Kappe" && info["version"]?.isEmpty == false)
        #expect(result["instructions"] as? String == "Read-only access to the user's Kappe screenshots on this Mac.")
        // A second initialize is refused, as before.
        let again = try #require(await session.reply(to: Self.claudeCodeInitialize))
        #expect(again.contains(#""code":-32600"#))
    }

    @Test func versionNegotiation() async throws {
        // The Claude app sends 2025-06-18; older supported versions are kept; an unknown one gets the latest.
        for (sent, answered) in [("2025-06-18", "2025-06-18"), ("2025-03-26", "2025-03-26"), ("2024-11-05", "2024-11-05"),
                                 ("2024-10-07", "2025-11-25"), ("2099-01-01", "2025-11-25")] {
            let session = MCPSession(tools: KappeTools())
            let line = try #require(await session.reply(to:
                #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":""# + sent + #"","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}"#))
            let result = try #require((try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["result"] as? [String: Any])
            #expect(result["protocolVersion"] as? String == answered, "sent \(sent)")
        }
    }

    @Test func protocolErrors() async throws {
        let session = MCPSession(tools: KappeTools())
        func object(_ line: String) async throws -> [String: Any] {
            let reply = try #require(await session.reply(to: line))
            return try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        }
        // Notifications never get a reply, known or not, well-formed or not.
        #expect(await session.reply(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(await session.reply(to: #"{"jsonrpc":"2.0","method":"nope"}"#) == nil)
        #expect(await session.reply(to: #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#) == nil)
        #expect(await session.reply(to: "") == nil)
        // A response from the client is not answered either.
        #expect(await session.reply(to: #"{"jsonrpc":"2.0","id":9,"result":{}}"#) == nil)

        let parse = try await object("{nope")
        #expect((parse["error"] as? [String: Any])?["code"] as? Int == -32700 && parse["id"] is NSNull)
        let missing = try await object(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{}}"#)
        #expect((missing["error"] as? [String: Any])?["code"] as? Int == -32602 && missing["id"] as? Int == 7)
        let badArgs = try await object(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"list_recent","arguments":[1]}}"#)
        #expect((badArgs["error"] as? [String: Any])?["code"] as? Int == -32602)
        let unknownTool = try await object(#"{"jsonrpc":"2.0","id":"x","method":"tools/call","params":{"name":"delete_all"}}"#)
        let error = try #require(unknownTool["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32602 && unknownTool["id"] as? String == "x")
        #expect((error["data"] as? [String: String])?["detail"]?.hasPrefix("Unknown tool delete_all.") == true)
        let noVersion = try await object(#"{"jsonrpc":"2.0","id":10,"method":"initialize","params":{}}"#)
        #expect((noVersion["error"] as? [String: Any])?["code"] as? Int == -32602)
    }
}

/// Text notes (Phase 11): list_notes, get_note, note matches in search, gated by Search by text in captures.
@Suite struct NoteToolTests {
    private func addNotes(_ f: Fixture) async throws -> (shipping: Note, wifi: Note, trashed: Note) {
        let store = CaptureStore(database: try IndexDatabase(url: f.index))
        let base = f.recent.createdAt
        let shipping = Note(captureID: f.recent.id, relativePath: "a.md", title: "Shipping rates, December",
                            createdAt: base.addingTimeInterval(30), modifiedAt: base.addingTimeInterval(90))
        let wifi = Note(captureID: f.starred.id, relativePath: "b.md", title: "Wi-Fi, studio", createdAt: base.addingTimeInterval(-30))
        let trashed = Note(captureID: f.missing.id, relativePath: "d.md", title: "Old parcel list", createdAt: base,
                           deletedAt: base.addingTimeInterval(10))
        try await store.insertNote(shipping, body: "# Shipping rates, December\n\nParcel rates within Germany\n\n- Tracking included")
        try await store.insertNote(wifi, body: "Wi-Fi, studio\nNetwork Studio-5G")
        try await store.insertNote(trashed, body: "Old parcel list")
        return (shipping, wifi, trashed)
    }

    @Test func listNotesNewestFirstWithoutDeleted() async throws {
        let f = try await Fixture()
        let n = try await addNotes(f)
        let list = texts(try await f.tools.call("list_notes", arguments: nil)).joined()
        #expect(list.hasPrefix("2 text notes, newest first:"))
        #expect(list.contains("note id: \(Capture.key(n.shipping.id))\ntitle: Shipping rates, December\ntime: 2026-12-07T11:06:02+01:00"
            + "\nmodified: 2026-12-07T11:07:02+01:00\nsource capture id: \(Capture.key(f.recent.id))"))
        #expect(list.range(of: Capture.key(n.shipping.id))!.lowerBound < list.range(of: Capture.key(n.wifi.id))!.lowerBound)
        #expect(!list.contains(Capture.key(n.trashed.id)))
        let since = texts(try await f.tools.call("list_notes", arguments: ["since": .string("2026-12-07T11:05:32+01:00")])).joined()
        #expect(since.hasPrefix("1 text note:") && since.contains("Shipping rates"))
        let one = texts(try await f.tools.call("list_notes", arguments: ["limit": .int(1)])).joined()
        #expect(one.hasPrefix("1 text note:"))
        await #expect(throws: MCPError.self) { try await f.tools.call("list_notes", arguments: ["limit": .int(51)]) }
    }

    @Test func getNoteReturnsTheMarkdownBody() async throws {
        let f = try await Fixture()
        let n = try await addNotes(f)
        let note = texts(try await f.tools.call("get_note", arguments: ["id": .string(n.shipping.id.uuidString)])).joined()
        #expect(note.hasPrefix("note id: \(Capture.key(n.shipping.id))\ntitle: Shipping rates, December"))
        #expect(note.contains("source capture id: \(Capture.key(f.recent.id))"))
        #expect(note.hasSuffix("\n\n# Shipping rates, December\n\nParcel rates within Germany\n\n- Tracking included"))
        await #expect(throws: MCPError.self) {
            try await f.tools.call("get_note", arguments: ["id": .string(n.trashed.id.uuidString)])
        }
        await #expect(throws: MCPError.invalidParams("id must be a note id as returned by list_notes or search.")) {
            try await f.tools.call("get_note", arguments: ["id": .string("nope")])
        }
    }

    @Test func searchFindsNotes() async throws {
        let f = try await Fixture()
        let n = try await addNotes(f)
        let hit = texts(try await f.tools.call("search", arguments: ["query": .string("germany")])).joined()
        // The capture the note was kept from matches through its note, and the note itself is listed.
        #expect(hit.hasPrefix("1 capture matches “germany”:"))
        #expect(hit.contains("1 text note matches:\n\nnote id: \(Capture.key(n.shipping.id))"))
        #expect(hit.contains("**Germany**"))
        let deleted = texts(try await f.tools.call("search", arguments: ["query": .string("parcel list")])).joined()
        #expect(deleted == "No captures match “parcel list”.")
    }

    @Test func notesFollowTheTextSearchSwitch() async throws {
        let f = try await Fixture()
        let n = try await addNotes(f)
        f.set(recent: true, search: false, starred: true)
        #expect(texts(try await f.tools.call("list_notes", arguments: nil)) == [ReadSwitches.notesOff])
        #expect(texts(try await f.tools.call("get_note", arguments: ["id": .string(n.wifi.id.uuidString)])) == [ReadSwitches.notesOff])
        #expect(texts(try await f.tools.call("search", arguments: ["query": .string("studio")])) == [ReadSwitches.searchOff])
        f.set()
        #expect(texts(try await f.tools.call("list_notes", arguments: nil)).joined().hasPrefix("2 text notes"))
    }

    @Test func noteFormatterLeavesOutWhatIsUnknown() {
        let n = Note(id: UUID(uuidString: "6F1C2D3E-1111-4222-8333-944455566677")!, captureID: nil, relativePath: "x.md", title: "",
                     createdAt: Date(timeIntervalSince1970: 1_796_637_932), aiCleaned: true)
        #expect(NoteFormatter.metadata(n, timeZone: TimeZone(secondsFromGMT: 3600)!) == """
        note id: 6f1c2d3e-1111-4222-8333-944455566677
        title: Untitled
        time: 2026-12-07T11:05:32+01:00
        cleaned up by Apple Intelligence: yes
        """)
    }
}

/// Input a hostile or broken client could send (1.0 audit).
@Suite struct HostileInputTests {
    private func object(_ session: MCPSession, _ line: String) async throws -> [String: Any] {
        let reply = try #require(await session.reply(to: line))
        return try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    /// Deep nesting overflowed the decoder's stack and killed the process; it is refused before decoding.
    @Test func deepNestingIsRefused() async throws {
        let session = MCPSession(tools: KappeTools())
        let deep = String(repeating: "[", count: 5_000) + String(repeating: "]", count: 5_000)
        let reply = try await object(session, #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":"# + deep + "}}")
        #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32600 && reply["id"] is NSNull)
        // Brackets inside strings do not count; ordinary requests still work.
        let fine = try await object(session, #"{"jsonrpc":"2.0","id":2,"method":"ping","params":{"x":"[[[[[[\"{{{{"}}"#)
        #expect(fine["result"] != nil && fine["id"] as? Int == 2)
        #expect(MCPSession.depth(of: Array(#"{"a":[{"b":"]]]"}]}"#.utf8)) == 3)
    }

    /// Ids that cannot be echoed exactly are refused instead of answered with id null.
    @Test func unrepresentableIDsAreRefused() async throws {
        let session = MCPSession(tools: KappeTools())
        for id in ["1.5", "true", "{}", "99999999999999999999"] {
            let reply = try await object(session, #"{"jsonrpc":"2.0","id":"# + id + #","method":"ping"}"#)
            #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32600, "id \(id)")
        }
        let ok = try await object(session, #"{"jsonrpc":"2.0","id":0,"method":"ping"}"#)
        #expect(ok["id"] as? Int == 0 && ok["result"] != nil)
    }

    /// Every request sent before stdin closes is answered before kappe-mcp exits.
    @Test(.timeLimit(.minutes(1))) func repliesSurviveStdinClosing() throws {
        let exe = EndToEndTests.executable
        try #require(FileManager.default.isExecutableFile(atPath: exe.path), "kappe-mcp not built at \(exe.path)")
        for _ in 0..<40 {
            let c = try EndToEndTests.Connector()
            c.send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)
            c.send(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
            #expect(c.finish() == 0)
            #expect(c.has(1) && c.has(2))
        }
    }

    /// A line past the limit is dropped and answered as a parse error; the next line still works.
    @Test(.timeLimit(.minutes(1))) func overlongLineIsRefused() throws {
        let c = try EndToEndTests.Connector()
        c.send(String(repeating: "a", count: MCPSession.maxLineBytes + 10))
        c.send(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)
        #expect(c.finish() == 0)
        #expect(c.has(3))
        #expect(c.messages.contains { ($0["error"] as? [String: Any])?["code"] as? Int == -32700 })
    }
}

@Suite struct SwitchReadingTests {
    /// Read through CFPreferences: works inside Kappe.app, where the domain is the process's own bundle id.
    @Test func switchesAndFolderAreRead() {
        let suite = "pro.kappe.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.set(false, forKey: Settings.Key.claudeReadsRecent)
        d.set("/Volumes/Studio/Kappe", forKey: Settings.Key.saveFolderPath)
        d.synchronize()
        #expect(ReadSwitches.load(suite: suite) == ReadSwitches(recent: false, textSearch: true, starred: true))
        #expect(ReadSwitches.saveFolder(suite: suite).path == "/Volumes/Studio/Kappe")
        d.removePersistentDomain(forName: suite)
    }
}
