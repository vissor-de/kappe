// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// The tools of docs/02-architecture.md, "Kappe connector for Claude (MCP)". Read-only: the index is
/// opened read-only for each call, image files are only read, nothing is written and nothing goes on the network.
public struct KappeTools: Sendable {
    public struct Environment: Sendable {
        public var indexURL: URL
        /// Defaults domain with the app's settings (the switches and the library folder).
        public var defaultsSuite: String
        public var timeZone: TimeZone

        /// In a Debug build, with `-KappeBenchmarkRoot <folder>` (as the app's benchmark), the index, library and
        /// settings are the ones inside that folder, never the user's: the end-to-end test runs kappe-mcp that way.
        public init(indexURL: URL = Paths.indexDatabase, defaultsSuite: String = Environment.appSuite,
                    timeZone: TimeZone = .current) {
            self.indexURL = indexURL
            self.defaultsSuite = defaultsSuite
            self.timeZone = timeZone
        }

        public static var appSuite: String {
            #if DEBUG
            Paths.benchmarkRoot == nil ? ReadSwitches.appDomain : Settings.benchmarkSuite
            #else
            ReadSwitches.appDomain
            #endif
        }
    }

    public let environment: Environment

    public init(environment: Environment = Environment()) {
        self.environment = environment
    }

    // MARK: Limits

    public static let recentLimit = 1...20, recentDefault = 5
    public static let latestCount = 1...5, latestDefault = 1
    public static let maxEdgeRange = 100...4096, maxEdgeDefault = ImageDownscale.defaultMaxEdge
    public static let searchLimit = 1...20, searchDefault = 10
    public static let starredLimit = 1...50, starredDefault = 20
    public static let notesLimit = 1...50, notesDefault = 20
    /// Note matches added to a search, after the capture matches.
    public static let searchNotesLimit = 5

    // MARK: Catalog

    public static let names = ["list_recent", "get_screenshot", "get_latest", "search", "list_starred", "list_notes", "get_note"]

    public static var catalog: [Tool] {
        let readOnly = Tool.Annotations(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
        func integer(_ description: String, _ range: ClosedRange<Int>, _ fallback: Int) -> Value {
            .object(["type": "integer", "description": .string(description), "minimum": .int(range.lowerBound),
                     "maximum": .int(range.upperBound), "default": .int(fallback)])
        }
        func schema(_ properties: [String: Value], required: [String] = []) -> Value {
            .object(["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }),
                     "additionalProperties": false])
        }
        return [
            Tool(name: "list_recent", title: "List recent captures",
                 description: "Kappe's most recent screenshots, newest first: id, time, app, window title, size, starred.",
                 inputSchema: schema([
                    "limit": integer("How many captures to list.", recentLimit, recentDefault),
                    "since": .object(["type": "string", "format": "date-time",
                                      "description": "Only captures taken at or after this ISO 8601 time."]),
                 ]), annotations: readOnly),
            Tool(name: "get_screenshot", title: "Get a screenshot",
                 description: "One Kappe capture as a PNG image, downscaled so its long edge is at most max_edge, plus its metadata.",
                 inputSchema: schema([
                    "id": .object(["type": "string", "description": "The capture id, from list_recent, get_latest, search or list_starred."]),
                    "max_edge": integer("Longest edge of the returned image in pixels. Never upscaled.", maxEdgeRange, maxEdgeDefault),
                 ], required: ["id"]), annotations: readOnly),
            Tool(name: "get_latest", title: "Get the latest screenshots",
                 description: "The newest Kappe captures as PNG images (long edge at most 1568 px) with their metadata.",
                 inputSchema: schema([
                    "count": integer("How many of the newest captures to return.", latestCount, latestDefault),
                 ]), annotations: readOnly),
            Tool(name: "search", title: "Search captures",
                 description: "Finds Kappe captures by the text in them (recognised on this Mac) and by title, note, app or file name, "
                    + "and Kappe text notes by their text. "
                    + "Every word must match, the last one as a prefix; accents and case are ignored. Returns each match with its snippet.",
                 inputSchema: schema([
                    "query": .object(["type": "string", "description": "Words to look for."]),
                    "limit": integer("How many matches to return.", searchLimit, searchDefault),
                 ], required: ["query"]), annotations: readOnly),
            Tool(name: "list_starred", title: "List starred captures",
                 description: "Kappe captures the user starred, newest first, with their metadata.",
                 inputSchema: schema([
                    "limit": integer("How many captures to list.", starredLimit, starredDefault),
                 ]), annotations: readOnly),
            Tool(name: "list_notes", title: "List text notes",
                 description: "Kappe text notes (text kept from screenshots, as Markdown), newest first: id, title, time and the capture it came from.",
                 inputSchema: schema([
                    "limit": integer("How many notes to list.", notesLimit, notesDefault),
                    "since": .object(["type": "string", "format": "date-time",
                                      "description": "Only notes kept at or after this ISO 8601 time."]),
                 ]), annotations: readOnly),
            Tool(name: "get_note", title: "Get a text note",
                 description: "One Kappe text note: its title, Markdown body, time and the id of the capture it came from.",
                 inputSchema: schema([
                    "id": .object(["type": "string", "description": "The note id, from list_notes or search."]),
                 ], required: ["id"]), annotations: readOnly),
        ]
    }

    // MARK: Calls

    public func call(_ name: String, arguments: [String: Value]?) async throws -> ToolResult {
        let args = ToolArguments(arguments)
        switch name {
        case "list_recent": return try await listRecent(args)
        case "get_screenshot": return try await getScreenshot(args)
        case "get_latest": return try await getLatest(args)
        case "search": return try await search(args)
        case "list_starred": return try await listStarred(args)
        case "list_notes": return try await listNotes(args)
        case "get_note": return try await getNote(args)
        default: throw MCPError.invalidParams("Unknown tool \(name). Kappe has: \(Self.names.joined(separator: ", ")).")
        }
    }

    private var switches: ReadSwitches { ReadSwitches.load(suite: environment.defaultsSuite) }

    private static func text(_ s: String) -> Tool.Content { .text(s) }

    func listRecent(_ args: ToolArguments) async throws -> ToolResult {
        let limit = try args.int("limit", default: Self.recentDefault, in: Self.recentLimit)
        let since = try args.date("since", timeZone: environment.timeZone)
        guard switches.recent else { return .init(content: [Self.text(ReadSwitches.recentOff)]) }
        let captures = try await store().recent(limit: limit, since: since)
        guard !captures.isEmpty else { return .init(content: [Self.text(since == nil ? "No captures yet." : "No captures since then.")]) }
        let heading = captures.count == 1 ? "1 capture:" : "\(captures.count) captures, newest first:"
        return .init(content: [Self.text(CaptureFormatter.list(captures, heading: heading, timeZone: environment.timeZone))])
    }

    func listStarred(_ args: ToolArguments) async throws -> ToolResult {
        let limit = try args.int("limit", default: Self.starredDefault, in: Self.starredLimit)
        guard switches.starred else { return .init(content: [Self.text(ReadSwitches.starredOff)]) }
        let captures = try await store().starred(limit: limit)
        guard !captures.isEmpty else { return .init(content: [Self.text("No starred captures.")]) }
        let heading = captures.count == 1 ? "1 starred capture:" : "\(captures.count) starred captures, newest first:"
        return .init(content: [Self.text(CaptureFormatter.list(captures, heading: heading, timeZone: environment.timeZone))])
    }

    func getScreenshot(_ args: ToolArguments) async throws -> ToolResult {
        let id = try args.id()
        let maxEdge = try args.int("max_edge", default: Self.maxEdgeDefault, in: Self.maxEdgeRange)
        let switches = switches
        if !switches.recent, !switches.textSearch, !switches.starred { return .init(content: [Self.text(ReadSwitches.allOff)]) }
        guard let capture = try await store().captures(ids: [id]).first else {
            throw MCPError.invalidParams("No capture with id \(Capture.key(id)) in Kappe. It may have been deleted.")
        }
        if let refusal = switches.screenshotRefusal(starredCapture: capture.starred) {
            return .init(content: [Self.text(refusal)])
        }
        let (content, missing) = images([capture], maxEdge: maxEdge)
        return .init(content: content + missing.map(Self.text))
    }

    func getLatest(_ args: ToolArguments) async throws -> ToolResult {
        let count = try args.int("count", default: Self.latestDefault, in: Self.latestCount)
        guard switches.recent else { return .init(content: [Self.text(ReadSwitches.recentOff)]) }
        let captures = try await store().recent(limit: count, since: nil)
        guard !captures.isEmpty else { return .init(content: [Self.text("No captures yet.")]) }
        let (content, missing) = images(captures, maxEdge: Self.maxEdgeDefault)
        return .init(content: content + missing.map(Self.text))
    }

    func search(_ args: ToolArguments) async throws -> ToolResult {
        let query = try args.string("query")
        let limit = try args.int("limit", default: Self.searchDefault, in: Self.searchLimit)
        guard switches.textSearch else { return .init(content: [Self.text(ReadSwitches.searchOff)]) }
        guard FTSQuery.make(query) != nil else { throw MCPError.invalidParams("query needs at least one letter or digit.") }
        let store = try store()
        let hits = Array(try await store.search(query).prefix(limit))
        let captures = try await store.captures(ids: hits.map(\.id))
        let noteHits = Array(((try? await store.searchNotes(query)) ?? []).prefix(Self.searchNotesLimit))
        let notes = try await notes(noteHits.map(\.id), store: store)
        let noteBlock = Self.noteMatches(notes, hits: noteHits, timeZone: environment.timeZone)
        guard !captures.isEmpty else {
            guard let noteBlock else { return .init(content: [Self.text("No captures match “\(query)”.")]) }
            return .init(content: [Self.text("No captures match “\(query)”.\n\n" + noteBlock)])
        }
        let snippets = Dictionary(hits.map { ($0.id, $0.snippet) }, uniquingKeysWith: { a, _ in a })
        let blocks = captures.map { c -> String in
            let match = snippets[c.id].flatMap { $0 }.map { "match: " + CaptureFormatter.snippet($0) }
                ?? "match: title, note, app, file name or AI description"
            return CaptureFormatter.metadata(c, timeZone: environment.timeZone) + "\n" + match
        }
        let heading = captures.count == 1 ? "1 capture matches “\(query)”:" : "\(captures.count) captures match “\(query)”, newest first:"
        return .init(content: [Self.text(([heading] + blocks + [noteBlock].compactMap { $0 }).joined(separator: "\n\n"))])
    }

    // MARK: Notes (Phase 11)

    /// Notes are gated by "Search by text in captures": the Claude settings have no switch of their own
    /// for them (Settings-claude-light.png), and a note is text read from a capture.
    func listNotes(_ args: ToolArguments) async throws -> ToolResult {
        let limit = try args.int("limit", default: Self.notesDefault, in: Self.notesLimit)
        let since = try args.date("since", timeZone: environment.timeZone)
        guard switches.textSearch else { return .init(content: [Self.text(ReadSwitches.notesOff)]) }
        let list = try await noteRead { try await $0.notes(limit: limit, since: since) }
        guard !list.isEmpty else { return .init(content: [Self.text(since == nil ? "No text notes yet." : "No text notes since then.")]) }
        let heading = list.count == 1 ? "1 text note:" : "\(list.count) text notes, newest first:"
        let blocks = list.map { NoteFormatter.metadata($0, timeZone: environment.timeZone) }
        return .init(content: [Self.text(([heading] + blocks).joined(separator: "\n\n"))])
    }

    func getNote(_ args: ToolArguments) async throws -> ToolResult {
        let id = try args.id(note: true)
        guard switches.textSearch else { return .init(content: [Self.text(ReadSwitches.notesOff)]) }
        let found = try await noteRead { store -> (Note, String)? in
            guard let note = try await store.note(id: id), note.deletedAt == nil else { return nil }
            return (note, try await store.noteBody(id: id) ?? "")
        }
        guard let (note, body) = found else {
            throw MCPError.invalidParams("No text note with id \(Capture.key(id)) in Kappe. It may have been deleted.")
        }
        return .init(content: [Self.text(NoteFormatter.metadata(note, timeZone: environment.timeZone) + "\n\n" + body)])
    }

    /// Note reads; an index from before notes (the app not opened since updating) has none.
    private func noteRead<T>(_ read: (CaptureStore) async throws -> T) async throws -> T {
        let store = try store()
        do {
            return try await read(store)
        } catch {
            Log.error("Reading notes failed: \(error.logSummary)")
            throw MCPError.internalError("Kappe's text notes could not be read. Open Kappe once to update its library index.")
        }
    }

    private func notes(_ ids: [UUID], store: CaptureStore) async throws -> [Note] {
        var out: [Note] = []
        for id in ids { if let note = try? await store.note(id: id), note.deletedAt == nil { out.append(note) } }
        return out
    }

    static func noteMatches(_ notes: [Note], hits: [NoteHit], timeZone: TimeZone) -> String? {
        guard !notes.isEmpty else { return nil }
        let snippets = Dictionary(hits.map { ($0.id, $0.snippet) }, uniquingKeysWith: { a, _ in a })
        let heading = notes.count == 1 ? "1 text note matches:" : "\(notes.count) text notes match, newest first:"
        let blocks = notes.map { n -> String in
            let match = snippets[n.id].flatMap { $0 }.map { "match: " + CaptureFormatter.snippet($0) } ?? "match: title"
            return NoteFormatter.metadata(n, timeZone: timeZone) + "\n" + match
        }
        return ([heading] + blocks).joined(separator: "\n\n")
    }

    // MARK: Helpers

    func store() throws -> CaptureStore {
        do {
            return CaptureStore(database: try IndexDatabase(readOnly: environment.indexURL))
        } catch IndexDatabase.ReadOnlyError.missing {
            throw MCPError.internalError("Kappe's library index was not found. Open Kappe once to create it.")
        } catch {
            Log.error("Opening the index failed: \(error.logSummary)")
            throw MCPError.internalError("Kappe's library index could not be read.")
        }
    }

    /// Image plus metadata per capture; captures whose file is missing or unreadable become notes.
    func images(_ captures: [Capture], maxEdge: Int) -> (content: [Tool.Content], missing: [String]) {
        let folder = ReadSwitches.saveFolder(suite: environment.defaultsSuite)
        var content: [Tool.Content] = [], missing: [String] = []
        for capture in captures {
            let url = capture.fileURL(saveFolder: folder)
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                missing.append("Skipped \(Capture.key(capture.id)): its file \(url.lastPathComponent) is missing.")
                continue
            }
            guard let png = ImageDownscale.png(of: url, maxEdge: maxEdge, maxBytes: ImageDownscale.mcpMaxBytes) else {
                missing.append("Skipped \(Capture.key(capture.id)): its file could not be read as an image.")
                continue
            }
            content.append(.image(data: png.data.base64EncodedString(), mimeType: "image/png"))
            var meta = CaptureFormatter.metadata(capture, timeZone: environment.timeZone)
            if png.width != capture.width || png.height != capture.height {
                meta += "\nimage: \(png.width) × \(png.height) px (downscaled)"
            }
            content.append(Self.text(meta))
        }
        return (content, missing)
    }
}

/// stderr only: stdout carries the protocol.
enum Log {
    static func error(_ message: String) {
        FileHandle.standardError.write(Data("kappe-mcp: \(message)\n".utf8))
    }
}
