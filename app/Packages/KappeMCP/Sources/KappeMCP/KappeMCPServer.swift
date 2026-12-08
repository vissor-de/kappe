// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import KappeCore

/// kappe-mcp: the Kappe connector for Claude over stdio (docs/02-architecture.md). Started on demand by
/// Claude Code or the Claude app; works whether or not Kappe is running.
///
/// The MCP stdio transport: newline-delimited JSON-RPC 2.0, one message per line on stdin and stdout,
/// logs on stderr only. Requests run concurrently (a slow screenshot does not hold up a ping); each reply is
/// written as one line, in the order the replies are ready.
public enum KappeMCPServer {
    public static let name = "kappe"
    public static let title = "Kappe"
    public static let instructions = "Read-only access to the user's Kappe screenshots on this Mac."

    /// Protocol versions kappe-mcp speaks, newest first. They include what Claude Code (2025-11-25) and the Claude app (2025-06-18) send today.
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static var latestVersion: String { supportedVersions[0] }

    /// The client's version when supported, otherwise the latest supported one (the client then decides).
    public static func negotiate(_ requested: String) -> String {
        supportedVersions.contains(requested) ? requested : latestVersion
    }

    /// Kappe's version: kappe-mcp sits in Kappe.app/Contents/MacOS, so the app bundle around it says.
    /// "dev" when run outside the app (swift test).
    public static let version: String = {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        guard exe.deletingLastPathComponent().lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              let app = Bundle(url: contents.deletingLastPathComponent()),
              let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return "dev" }
        return version
    }()

    /// Serves `input` until it closes, then waits for the replies still being worked on.
    public static func run(tools: KappeTools = KappeTools(), input: FileHandle = .standardInput,
                           output: FileHandle = .standardOutput) async {
        let session = MCPSession(tools: tools)
        let writer = LineWriter(output)
        let inFlight = InFlight()
        var line = Data()
        var tooLong = false
        do {
            for try await byte in input.bytes {
                guard byte == 0x0A else {
                    // A line past the limit is dropped up to its newline, then answered as a parse error.
                    if line.count < MCPSession.maxLineBytes { line.append(byte) } else { tooLong = true }
                    continue
                }
                if tooLong {
                    Log.error("line longer than \(MCPSession.maxLineBytes) bytes, dropped")
                    writer.write(MCPSession.encode(error: .parseError("Message too large"), id: nil))
                    tooLong = false
                } else {
                    await dispatch(line, session: session, writer: writer, inFlight: inFlight)
                }
                line = Data()
            }
        } catch {
            Log.error("reading stdin failed: \(error.logSummary)")
        }
        if !line.isEmpty { await dispatch(line, session: session, writer: writer, inFlight: inFlight) }
        await inFlight.waitForAll()
        writer.flush()
    }

    private static func dispatch(_ line: Data, session: MCPSession, writer: LineWriter, inFlight: InFlight) async {
        switch session.parse(line) {
        case .ignore:
            return
        case let .reply(data):
            writer.write(data)
        case let .notification(method, params):
            // notifications/initialized needs nothing; a cancelled request gets no reply (MCP cancellation).
            if method == "notifications/cancelled", let id = params?["requestId"].flatMap(RequestID.init) {
                await inFlight.cancel(id)
            }
        case let .request(id, method, params):
            let token = UUID()
            let task = Task {
                let reply = await session.respond(id: id, method: method, params: params)
                await inFlight.finish(token, reply: reply, writer: writer)
            }
            await inFlight.add(token, id: id, task)
        }
    }

    /// For main.swift: runs until the client closes stdin, then exits.
    public static func main() async -> Never {
        signal(SIGPIPE, SIG_IGN)   // a client that goes away mid-reply must not kill the process silently
        await run()
        exit(0)
    }
}

// MARK: - Messages

/// A JSON-RPC request id: a string or a number.
public enum RequestID: Hashable, Sendable, Encodable {
    case string(String)
    case number(Int)

    init?(_ value: Value) {
        switch value {
        case let .string(s): self = .string(s)
        case let .int(i): self = .number(i)
        case let .double(d) where d.rounded() == d && abs(d) < 1e15: self = .number(Int(d))
        default: return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .string(s): try c.encode(s)
        case let .number(n): try c.encode(n)
        }
    }
}

/// What one line on stdin is.
enum Incoming {
    case request(id: RequestID?, method: String, params: Value?)
    case notification(method: String, params: [String: Value]?)
    /// Answered at once (parse error, invalid request).
    case reply(Data)
    /// A response from the client or an empty line: nothing to do.
    case ignore
}

/// The protocol state and the method handlers, apart from stdio so tests can drive it line by line.
public final class MCPSession: @unchecked Sendable {
    private let tools: KappeTools
    private let lock = NSLock()
    private var initialized = false

    public init(tools: KappeTools) { self.tools = tools }

    /// One line in, the reply line out (nil for notifications and client responses). For tests; `run`
    /// handles requests concurrently.
    public func reply(to line: String) async -> String? {
        switch parse(Data(line.utf8)) {
        case .ignore, .notification: return nil
        case let .reply(data): return String(decoding: data, as: UTF8.self)
        case let .request(id, method, params):
            return String(decoding: await respond(id: id, method: method, params: params), as: UTF8.self)
        }
    }

    /// Longest line read (images go out, never in: real requests are a few KB).
    public static let maxLineBytes = 16 << 20
    /// Deepest nesting of arrays and objects accepted. Decoding is recursive and runs on a small task stack:
    /// a few hundred levels would overflow it and kill the process.
    public static let maxDepth = 64

    func parse(_ line: Data) -> Incoming {
        let trimmed = line.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
        guard trimmed.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return .ignore }
        guard Self.depth(of: trimmed) <= Self.maxDepth else {
            return .reply(Self.encode(error: .invalidRequest("Nested more than \(Self.maxDepth) levels deep"), id: nil))
        }
        guard let value = try? JSONDecoder().decode(Value.self, from: Data(trimmed)) else {
            Log.error("a line of \(line.count) bytes is not JSON")
            return .reply(Self.encode(error: .parseError(nil), id: nil))
        }
        guard case let .object(message) = value else {
            return .reply(Self.encode(error: .invalidRequest("Expected one JSON-RPC message object per line"), id: nil))
        }
        let hasID = message.keys.contains("id")
        let id = message["id"].flatMap(RequestID.init)
        if hasID, id == nil, message["id"] != .null {
            // An id that cannot be echoed exactly (1.5, true, an object, a number past 2^53): refused, not run.
            return .reply(Self.encode(error: .invalidRequest("id must be a string or an integer"), id: nil))
        }
        guard let method = message["method"]?.stringValue else {
            // A response to something we sent (we send no requests), or nonsense.
            if message["result"] != nil || message["error"] != nil { return .ignore }
            return hasID ? .reply(Self.encode(error: .invalidRequest("Missing method"), id: id)) : .ignore
        }
        guard message["jsonrpc"]?.stringValue == "2.0" else {
            return hasID ? .reply(Self.encode(error: .invalidRequest("jsonrpc must be \"2.0\""), id: id)) : .ignore
        }
        guard hasID else { return .notification(method: method, params: message["params"]?.objectValue) }
        return .request(id: id, method: method, params: message["params"])
    }

    /// Greatest nesting of `[` and `{` outside strings, counted without decoding.
    static func depth(of bytes: some Collection<UInt8>) -> Int {
        var depth = 0, deepest = 0, inString = false, escaped = false
        for byte in bytes {
            if inString {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x22: inString = true
            case 0x5B, 0x7B:
                depth += 1
                deepest = max(deepest, depth)
            case 0x5D, 0x7D: depth -= 1
            default: break
            }
        }
        return deepest
    }

    func respond(id: RequestID?, method: String, params: Value?) async -> Data {
        do {
            switch method {
            case "initialize":
                return Self.encode(result: try initialize(params), id: id)
            case "ping":
                return Self.encode(result: [String: String](), id: id)
            case "tools/list":
                return Self.encode(result: ToolList(tools: KappeTools.catalog), id: id)
            case "tools/call":
                return Self.encode(result: try await call(params), id: id)
            default:
                throw MCPError.methodNotFound("Unknown method: \(method)")
            }
        } catch let error as MCPError {
            return Self.encode(error: error, id: id)
        } catch {
            Log.error("\(method) failed: \(error.logSummary)")
            return Self.encode(error: .internalError("Kappe could not answer \(method)."), id: id)
        }
    }

    // MARK: Methods

    private struct InitializeResult: Encodable {
        struct Capabilities: Encodable {
            struct Tools: Encodable { let listChanged: Bool }
            let tools: Tools
        }
        struct ServerInfo: Encodable { let name, title, version: String }
        let protocolVersion: String
        let capabilities: Capabilities
        let serverInfo: ServerInfo
        let instructions: String
    }

    private func initialize(_ params: Value?) throws -> InitializeResult {
        guard let requested = params?.objectValue?["protocolVersion"]?.stringValue else {
            throw MCPError.invalidParams("protocolVersion is required.")
        }
        try lock.withLock {
            guard !initialized else { throw MCPError.invalidRequest("Server is already initialized") }
            initialized = true
        }
        return InitializeResult(
            protocolVersion: KappeMCPServer.negotiate(requested),
            capabilities: .init(tools: .init(listChanged: false)),
            serverInfo: .init(name: KappeMCPServer.name, title: KappeMCPServer.title, version: KappeMCPServer.version),
            instructions: KappeMCPServer.instructions)
    }

    private struct ToolList: Encodable { let tools: [Tool] }

    private func call(_ params: Value?) async throws -> ToolResult {
        guard let object = params?.objectValue, let name = object["name"]?.stringValue else {
            throw MCPError.invalidParams("tools/call needs the name of a tool.")
        }
        let arguments: [String: Value]?
        switch object["arguments"] {
        case nil, .null?: arguments = nil
        case let .object(o)?: arguments = o
        default: throw MCPError.invalidParams("arguments must be an object.")
        }
        do {
            return try await tools.call(name, arguments: arguments)
        } catch let error as MCPError {
            throw error
        } catch {
            Log.error("\(name) failed: \(error.logSummary)")
            throw MCPError.internalError("Kappe could not answer \(name).")
        }
    }

    // MARK: Encoding

    private struct Success<R: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: RequestID?
        let result: R

        private enum Keys: String, CodingKey { case jsonrpc, id, result }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(jsonrpc, forKey: .jsonrpc)
            try c.encode(id, forKey: .id)   // null when the request's id was null
            try c.encode(result, forKey: .result)
        }
    }

    private struct Failure: Encodable {
        let jsonrpc = "2.0"
        let id: RequestID?
        let error: MCPError

        private enum Keys: String, CodingKey { case jsonrpc, id, error }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(jsonrpc, forKey: .jsonrpc)
            try c.encode(id, forKey: .id)   // null when it could not be read (parse error)
            try c.encode(error, forKey: .error)
        }
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]   // compact: never a newline inside a message
        return e
    }

    static func encode<R: Encodable>(result: R, id: RequestID?) -> Data {
        do {
            return try encoder().encode(Success(id: id, result: result))
        } catch {
            Log.error("encoding a reply failed: \(error.logSummary)")
            return encode(error: .internalError("The reply could not be encoded."), id: id)
        }
    }

    static func encode(error: MCPError, id: RequestID?) -> Data {
        (try? encoder().encode(Failure(id: id, error: error)))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
    }
}

// MARK: - Output and in-flight requests

/// Writes each message as one line on its own serial queue: the reader never waits for a large image reply
/// to go out, and lines never interleave.
final class LineWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "pro.kappe.mcp.stdout")

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ message: Data) {
        var buffer = message
        buffer.append(0x0A)
        let line = buffer
        queue.async { [handle] in
            do { try handle.write(contentsOf: line) } catch { Log.error("writing stdout failed: \(error.logSummary)") }
        }
    }

    /// Waits until every line queued so far is written.
    func flush() { queue.sync {} }
}

/// Requests being worked on, so a cancelled one gets no reply and stdin's end waits for the rest. Each request
/// is tracked by its own token (ids may repeat), and stays tracked until its reply is queued for writing.
actor InFlight {
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var ids: [UUID: RequestID] = [:]
    private var cancelled: Set<UUID> = []
    /// Requests that finished before `add` ran for them.
    private var finished: Set<UUID> = []

    func add(_ token: UUID, id: RequestID?, _ task: Task<Void, Never>) {
        guard finished.remove(token) == nil else { return }
        tasks[token] = task
        ids[token] = id
    }

    /// Queues the reply unless the request was cancelled, then forgets the request.
    func finish(_ token: UUID, reply: Data, writer: LineWriter) {
        if !cancelled.contains(token) { writer.write(reply) }
        if tasks.removeValue(forKey: token) == nil { finished.insert(token) }
        ids[token] = nil
        cancelled.remove(token)
    }

    /// notifications/cancelled: the requests with this id still being worked on get no reply.
    func cancel(_ id: RequestID) {
        for (token, requestID) in ids where requestID == id {
            cancelled.insert(token)
            tasks[token]?.cancel()
        }
    }

    func waitForAll() async {
        while let (token, task) = tasks.first {
            await task.value
            tasks[token] = nil
        }
    }
}
