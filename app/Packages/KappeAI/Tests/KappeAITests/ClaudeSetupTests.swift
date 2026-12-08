// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
@testable import KappeAI
import Testing

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-setup-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func json(_ url: URL) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

@Suite struct ClaudeDesktopConfigTests {
    let exe = URL(fileURLWithPath: "/Users/me/Desktop/kappe/build/Kappe.app/Contents/MacOS/kappe-mcp")

    @Test func addKeepsEveryOtherKeyAndWritesABackup() throws {
        let dir = try tempDir()
        let config = dir.appendingPathComponent("claude_desktop_config.json")
        let original = #"{"globalShortcut":"Alt+Space","mcpServers":{"files":{"command":"npx","args":["-y","fs"]}},"theme":{"dark":true}}"#
        try Data(original.utf8).write(to: config)
        try ClaudeDesktopConfig.add(executable: exe, at: config)

        let root = try json(config)
        #expect(root["globalShortcut"] as? String == "Alt+Space")
        #expect((root["theme"] as? [String: Any])?["dark"] as? Bool == true)
        let servers = try #require(root["mcpServers"] as? [String: Any])
        #expect((servers["files"] as? [String: Any])?["args"] as? [String] == ["-y", "fs"])
        #expect((servers["kappe"] as? [String: Any])?["command"] as? String == exe.path)
        let backup = ClaudeDesktopConfig.backupURL(for: config)
        #expect(backup.lastPathComponent == "claude_desktop_config.json.kappe-backup")
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        #expect(ClaudeDesktopConfig.status(at: config, executable: exe) == .connected)
    }

    @Test func createsTheFileWhenMissing() throws {
        let config = try tempDir().appendingPathComponent("Claude/claude_desktop_config.json")
        try ClaudeDesktopConfig.add(executable: exe, at: config)
        let servers = try #require(try json(config)["mcpServers"] as? [String: Any])
        #expect(servers.count == 1)
        #expect(!FileManager.default.fileExists(atPath: ClaudeDesktopConfig.backupURL(for: config).path))
    }

    @Test func invalidJSONIsRefusedAndLeftAlone() throws {
        let config = try tempDir().appendingPathComponent("claude_desktop_config.json")
        let broken = #"{"mcpServers": {"files": }"#
        try Data(broken.utf8).write(to: config)
        #expect(throws: ClaudeDesktopConfig.ConfigError.invalidJSON) { try ClaudeDesktopConfig.add(executable: exe, at: config) }
        #expect(try String(contentsOf: config, encoding: .utf8) == broken)
        #expect(!FileManager.default.fileExists(atPath: ClaudeDesktopConfig.backupURL(for: config).path))
        try Data(#"[1, 2]"#.utf8).write(to: config)
        #expect(throws: ClaudeDesktopConfig.ConfigError.invalidJSON) { try ClaudeDesktopConfig.add(executable: exe, at: config) }
        #expect(ClaudeDesktopConfig.status(at: config, executable: exe) == .notConnected)
    }

    @Test func removeTakesOnlyKappeOut() throws {
        let config = try tempDir().appendingPathComponent("claude_desktop_config.json")
        try Data(#"{"mcpServers":{"files":{"command":"npx"}},"other":1}"#.utf8).write(to: config)
        try ClaudeDesktopConfig.add(executable: exe, at: config)
        let added = try String(contentsOf: config, encoding: .utf8)
        try ClaudeDesktopConfig.remove(at: config)
        let root = try json(config)
        #expect(root["other"] as? Int == 1)
        #expect((root["mcpServers"] as? [String: Any])?.keys.sorted() == ["files"])
        #expect(try String(contentsOf: ClaudeDesktopConfig.backupURL(for: config), encoding: .utf8) == added)
        #expect(ClaudeDesktopConfig.status(at: config, executable: exe) == .notConnected)
    }

    @Test func entryShownInTheSheet() {
        #expect(ClaudeDesktopConfig.entryJSON(executable: exe)
                == "\"kappe\": {\n  \"command\": \"/Users/me/Desktop/kappe/build/Kappe.app/Contents/MacOS/kappe-mcp\"\n}")
    }
}

@Suite struct StalePathTests {
    @Test func detectsAnotherCopy() throws {
        let mine = URL(fileURLWithPath: "/Users/me/Desktop/kappe/build/Kappe.app/Contents/MacOS/kappe-mcp")
        #expect(ClaudeSetup.status(configuredCommand: mine.path, executable: mine) == .connected)
        #expect(ClaudeSetup.status(configuredCommand: "/Users/me/Desktop/kappe/build/../build/Kappe.app/Contents/MacOS/kappe-mcp",
                                   executable: mine) == .connected)
        #expect(ClaudeSetup.status(configuredCommand: "/Applications/Kappe.app/Contents/MacOS/kappe-mcp", executable: mine)
                == .stale(path: "/Applications/Kappe.app/Contents/MacOS/kappe-mcp"))
        #expect(ClaudeSetup.status(configuredCommand: nil, executable: mine) == .notConnected)
        #expect(ClaudeSetup.status(configuredCommand: "  ", executable: mine) == .notConnected)

        // In the Claude app's file.
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-stale-\(UUID().uuidString).json")
        try ClaudeDesktopConfig.add(executable: URL(fileURLWithPath: "/Applications/Kappe.app/Contents/MacOS/kappe-mcp"), at: config)
        #expect(ClaudeDesktopConfig.status(at: config, executable: mine) == .stale(path: "/Applications/Kappe.app/Contents/MacOS/kappe-mcp"))
        try ClaudeDesktopConfig.add(executable: mine, at: config)   // Update
        #expect(ClaudeDesktopConfig.status(at: config, executable: mine) == .connected)
    }

    @Test func claudeCodeGetOutput() {
        let output = """
        kappe:
          Scope: User config (available in all your projects)
          Status: ✓ Connected
          Type: stdio
          Command: /Applications/Kappe.app/Contents/MacOS/kappe-mcp
          Args:
          Environment:

        To remove this server, run: claude mcp remove "kappe" -s user
        """
        #expect(ClaudeCodeCLI.command(fromGetOutput: output) == "/Applications/Kappe.app/Contents/MacOS/kappe-mcp")
        #expect(ClaudeCodeCLI.command(fromGetOutput: "No MCP server found with name: kappe") == nil)
    }
}

@Suite struct ClaudeCodeCLITests {
    @Test func searchOrderAndCommands() {
        let home = URL(fileURLWithPath: "/Users/me")
        let paths = ClaudeCodeCLI.candidates(path: "/usr/bin:/opt/homebrew/bin", home: home).map(\.path)
        #expect(paths == ["/usr/bin/claude", "/opt/homebrew/bin/claude", "/Users/me/.claude/local/claude",
                          "/Users/me/.local/bin/claude", "/usr/local/bin/claude"])
        let exe = URL(fileURLWithPath: "/Users/me/Desktop/kappe/build/Kappe.app/Contents/MacOS/kappe-mcp")
        #expect(ClaudeCodeCLI.addArguments(executable: exe) == ["mcp", "add", "--scope", "user", "kappe", "--", exe.path])
        #expect(ClaudeCodeCLI.addCommand(executable: exe) == "claude mcp add --scope user kappe -- \(exe.path)")
        #expect(ClaudeCodeCLI.addCommand(executable: URL(fileURLWithPath: "/Users/me/My Apps/Kappe.app/Contents/MacOS/kappe-mcp"))
                == "claude mcp add --scope user kappe -- '/Users/me/My Apps/Kappe.app/Contents/MacOS/kappe-mcp'")
        #expect(ClaudeSetup.executable(in: URL(fileURLWithPath: "/Applications/Kappe.app")).path
                == "/Applications/Kappe.app/Contents/MacOS/kappe-mcp")
        let env = ClaudeCodeCLI.environment(for: URL(fileURLWithPath: "/Users/me/.claude/local/claude"), base: ["PATH": "/usr/bin"], home: home)
        #expect(env["PATH"]?.hasPrefix("/Users/me/.claude/local:/opt/homebrew/bin:/usr/local/bin") == true)
    }
}

@Suite struct ClaudeConfigLinkTests {
    let exe = URL(fileURLWithPath: "/Applications/Kappe.app/Contents/MacOS/kappe-mcp")

    /// A config kept by a dotfile manager: the link stays a link, its target is changed, permissions stay,
    /// and the backup is a real copy.
    @Test func symlinkedConfigStaysALink() throws {
        let dir = try tempDir()
        let target = dir.appendingPathComponent("dotfiles/claude.json")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = #"{"mcpServers":{}}"#
        try Data(original.utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let link = dir.appendingPathComponent("claude_desktop_config.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try ClaudeDesktopConfig.add(executable: exe, at: link)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(ClaudeDesktopConfig.status(at: link, executable: exe) == .connected)
        let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let backup = ClaudeDesktopConfig.backupURL(for: link)
        #expect(try FileManager.default.attributesOfItem(atPath: backup.path)[.type] as? FileAttributeType == .typeRegular)
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
    }
}
