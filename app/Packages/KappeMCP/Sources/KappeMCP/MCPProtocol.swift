// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// The parts of the Model Context Protocol kappe-mcp needs, without third-party code: JSON values, JSON-RPC
// errors, tools and their results. Field names and shapes follow the MCP specification
// (https://modelcontextprotocol.io/specification).

/// Any JSON value.
public enum Value: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([Value])
    case object([String: Value])

    public var isNull: Bool { self == .null }

    public var stringValue: String? {
        if case let .string(s) = self { s } else { nil }
    }

    public var objectValue: [String: Value]? {
        if case let .object(o) = self { o } else { nil }
    }
}

extension Value: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([Value].self) { self = .array(a) }
        else if let o = try? c.decode([String: Value].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(b): try c.encode(b)
        case let .int(i): try c.encode(i)
        case let .double(d): try c.encode(d)
        case let .string(s): try c.encode(s)
        case let .array(a): try c.encode(a)
        case let .object(o): try c.encode(o)
        }
    }
}

extension Value: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(nilLiteral: ()) { self = .null }
}

/// A JSON-RPC error. The message is "<standard text>: <detail>" and `data` carries `{"detail": …}`, as the
/// SDK sent them, so clients see the same errors as before.
public enum MCPError: Error, Hashable, Sendable {
    case parseError(String?)        // -32700
    case invalidRequest(String?)    // -32600
    case methodNotFound(String?)    // -32601
    case invalidParams(String?)     // -32602
    case internalError(String?)     // -32603

    public var code: Int {
        switch self {
        case .parseError: -32700
        case .invalidRequest: -32600
        case .methodNotFound: -32601
        case .invalidParams: -32602
        case .internalError: -32603
        }
    }

    public var detail: String? {
        switch self {
        case let .parseError(d), let .invalidRequest(d), let .methodNotFound(d), let .invalidParams(d), let .internalError(d): d
        }
    }

    public var message: String {
        let base = switch self {
        case .parseError: "Parse error: Invalid JSON"
        case .invalidRequest: "Invalid Request"
        case .methodNotFound: "Method not found"
        case .invalidParams: "Invalid params"
        case .internalError: "Internal error"
        }
        return base + (detail.map { ": \($0)" } ?? "")
    }
}

extension MCPError: Encodable {
    private enum Keys: String, CodingKey { case code, message, data }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(code, forKey: .code)
        try c.encode(message, forKey: .message)
        if let detail { try c.encode(["detail": detail], forKey: .data) }
    }
}

/// One tool of tools/list.
public struct Tool: Encodable, Sendable {
    /// Hints for clients (MCP ToolAnnotations); every Kappe tool is read-only and idempotent.
    public struct Annotations: Encodable, Hashable, Sendable {
        public var readOnlyHint: Bool?
        public var destructiveHint: Bool?
        public var idempotentHint: Bool?
        public var openWorldHint: Bool?

        public init(readOnlyHint: Bool? = nil, destructiveHint: Bool? = nil, idempotentHint: Bool? = nil,
                    openWorldHint: Bool? = nil) {
            self.readOnlyHint = readOnlyHint
            self.destructiveHint = destructiveHint
            self.idempotentHint = idempotentHint
            self.openWorldHint = openWorldHint
        }
    }

    /// One item of a tool result's content.
    public enum Content: Hashable, Sendable, Encodable {
        case text(String)
        /// Base64 image data.
        case image(data: String, mimeType: String)

        private enum Keys: String, CodingKey { case type, text, data, mimeType }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            switch self {
            case let .text(text):
                try c.encode("text", forKey: .type)
                try c.encode(text, forKey: .text)
            case let .image(data, mimeType):
                try c.encode("image", forKey: .type)
                try c.encode(data, forKey: .data)
                try c.encode(mimeType, forKey: .mimeType)
            }
        }
    }

    public let name: String
    public let title: String?
    public let description: String
    public let inputSchema: Value
    public let annotations: Annotations

    public init(name: String, title: String? = nil, description: String, inputSchema: Value, annotations: Annotations) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
    }
}

/// The result of tools/call: content, and `isError` only for a tool-level error.
public struct ToolResult: Encodable, Hashable, Sendable {
    public let content: [Tool.Content]
    public let isError: Bool?

    public init(content: [Tool.Content], isError: Bool? = nil) {
        self.content = content
        self.isError = isError
    }
}
