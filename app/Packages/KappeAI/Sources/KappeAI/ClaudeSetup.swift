// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One-click setup of the Kappe connector (docs/02-architecture.md, "Kappe connector for Claude (MCP)").
/// Always uses the kappe-mcp inside the running app bundle, never a fixed /Applications path, so a copy in
/// ~/Desktop/kappe/build works too. A connection pointing at another Kappe copy is "stale" and can be updated.
public enum ClaudeSetup {
    public static let serverName = "kappe"

    /// kappe-mcp inside `bundle` (the running Kappe.app).
    public static func executable(in bundle: URL) -> URL {
        bundle.appendingPathComponent("Contents/MacOS/kappe-mcp")
    }

    public enum Status: Equatable, Sendable {
        case notConnected
        case connected
        /// Set up, but for a kappe-mcp at another path (another copy of Kappe).
        case stale(path: String)
    }

    /// Compares a configured command with this bundle's kappe-mcp (symlinks and `..` resolved).
    public static func status(configuredCommand: String?, executable: URL) -> Status {
        guard let command = configuredCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else {
            return .notConnected
        }
        let configured = URL(fileURLWithPath: (command as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
        let mine = executable.standardizedFileURL.resolvingSymlinksInPath()
        return configured.path == mine.path ? .connected : .stale(path: configured.path)
    }
}

// MARK: - Claude Code

/// The `claude` command line tool.
public enum ClaudeCodeCLI {
    /// Where `claude` is looked for: every PATH entry, then the installer's and Homebrew's usual places.
    public static func candidates(path: String?, home: URL) -> [URL] {
        var urls = (path ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent("claude") }
        urls += [
            home.appendingPathComponent(".claude/local/claude"),
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    public static func find(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        candidates(path: environment["PATH"], home: home).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func addArguments(executable: URL) -> [String] {
        ["mcp", "add", "--scope", "user", ClaudeSetup.serverName, "--", executable.path]
    }

    public static let removeArguments = ["mcp", "remove", "--scope", "user", ClaudeSetup.serverName]
    public static let getArguments = ["mcp", "get", ClaudeSetup.serverName]

    /// The command shown and copied when `claude` is not found.
    public static func addCommand(executable: URL) -> String {
        "claude mcp add --scope user \(ClaudeSetup.serverName) -- \(shellQuoted(executable.path))"
    }

    static func shellQuoted(_ s: String) -> String {
        s.allSatisfy { $0.isLetter || $0.isNumber || "/._-+".contains($0) } ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The "Command:" line of `claude mcp get kappe`.
    public static func command(fromGetOutput output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("command:") {
                let value = trimmed.dropFirst("command:".count).trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// PATH for running `claude`, which may be a Node script: its own folder plus the usual tool folders,
    /// since apps started from the Dock get a minimal PATH.
    public static func environment(for claude: URL, base: [String: String] = ProcessInfo.processInfo.environment,
                                   home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String: String] {
        var env = base
        let extra = [claude.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                     home.appendingPathComponent(".local/bin").path, "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = (base["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        env["PATH"] = (extra + existing).filter { seen.insert($0).inserted }.joined(separator: ":")
        return env
    }
}

// MARK: - Claude app

/// ~/Library/Application Support/Claude/claude_desktop_config.json: adds or removes "mcpServers" › "kappe",
/// every other key kept, a backup (claude_desktop_config.json.kappe-backup) written before each change.
public enum ClaudeDesktopConfig {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    public enum ConfigError: Error, Equatable, LocalizedError {
        case invalidJSON
        case mcpServersNotAnObject

        public var errorDescription: String? {
            switch self {
            case .invalidJSON:
                "The Claude app's settings file isn't valid JSON, so Kappe left it alone. Fix or remove it, then try again."
            case .mcpServersNotAnObject:
                "The Claude app's settings file has an unexpected \"mcpServers\" value, so Kappe left it alone."
            }
        }
    }

    public static func backupURL(for config: URL) -> URL {
        config.deletingLastPathComponent().appendingPathComponent(config.lastPathComponent + ".kappe-backup")
    }

    /// Exactly what Connect adds, as shown in the confirmation sheet.
    public static func entryJSON(executable: URL) -> String {
        let escaped = executable.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(ClaudeSetup.serverName)\": {\n  \"command\": \"\(escaped)\"\n}"
    }

    /// The configured kappe command, nil when there is none (or the file is missing or unreadable).
    public static func configuredCommand(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any], let kappe = servers[ClaudeSetup.serverName] as? [String: Any]
        else { return nil }
        return kappe["command"] as? String
    }

    public static func status(at url: URL, executable: URL) -> ClaudeSetup.Status {
        ClaudeSetup.status(configuredCommand: configuredCommand(at: url), executable: executable)
    }

    /// Adds (or replaces) the kappe entry. Creates the file and its folder when missing.
    public static func add(executable: URL, at url: URL) throws {
        try modify(url) { servers in servers[ClaudeSetup.serverName] = ["command": executable.path] }
    }

    /// Removes the kappe entry; the rest stays.
    public static func remove(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try modify(url) { servers in servers[ClaudeSetup.serverName] = nil }
    }

    /// The file a symlinked config points at is the one changed (a dotfile manager keeps its link), its
    /// permissions stay, and the backup is a plain copy of the bytes before this change (never a link).
    private static func modify(_ link: URL, _ change: (inout [String: Any]) -> Void) throws {
        let fm = FileManager.default
        let url = link.resolvingSymlinksInPath()
        var root: [String: Any] = [:]
        var permissions: Any?
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            permissions = try? fm.attributesOfItem(atPath: url.path)[.posixPermissions]
            if !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
                guard let object = try? JSONSerialization.jsonObject(with: data), let dict = object as? [String: Any] else {
                    throw ConfigError.invalidJSON
                }
                root = dict
            }
            let backup = backupURL(for: link)
            try data.write(to: backup, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var servers: [String: Any] = [:]
        if let existing = root["mcpServers"] {
            guard let dict = existing as? [String: Any] else { throw ConfigError.mcpServersNotAnObject }
            servers = dict
        }
        change(&servers)
        root["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
        if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
    }
}
