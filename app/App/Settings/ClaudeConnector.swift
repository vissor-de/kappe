// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import KappeCore
import KappeAI
import Observation
import OSLog

/// Connects the Kappe connector (kappe-mcp in this app bundle) to Claude Code and the Claude app, and
/// tells whether each is connected, not connected, or pointing at another copy of Kappe.
@MainActor
@Observable
final class ClaudeConnector {
    static let shared = ClaudeConnector()
    nonisolated static let log = Logger(subsystem: "pro.kappe.Kappe", category: "claude-setup")

    /// The kappe-mcp of the running app, wherever it is (Applications, ~/Desktop/kappe/build, …).
    let executable = ClaudeSetup.executable(in: Bundle.main.bundleURL)
    let desktopConfig = ClaudeDesktopConfig.defaultURL

    private(set) var codeStatus: ClaudeSetup.Status = .notConnected
    private(set) var appStatus: ClaudeSetup.Status = .notConnected
    private(set) var codeBusy = false
    /// The message of the result alert.
    var notice: Notice?
    /// The confirmation sheet before the Claude app's settings file is changed.
    var pendingAppChange: AppChange?

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    enum AppChange: Identifiable {
        case add, remove
        var id: Self { self }
    }

    // MARK: Status

    func refresh() {
        appStatus = ClaudeDesktopConfig.status(at: desktopConfig, executable: executable)
        Task { await refreshCode() }
    }

    func refreshCode() async {
        guard let claude = ClaudeCodeCLI.find() else {
            codeStatus = .notConnected
            return
        }
        let result = await Self.run(claude, ClaudeCodeCLI.getArguments)
        if result.status == 0 {
            let command = ClaudeCodeCLI.command(fromGetOutput: result.output)
            codeStatus = command.map { ClaudeSetup.status(configuredCommand: $0, executable: executable) } ?? .connected
        } else {
            codeStatus = .notConnected
        }
    }

    // MARK: Claude Code

    /// Connect and Update: remove any kappe entry, then add this bundle's kappe-mcp.
    func connectCode() {
        guard let claude = ClaudeCodeCLI.find() else {
            let command = ClaudeCodeCLI.addCommand(executable: executable)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            notice = Notice(title: "Command copied",
                            message: "Kappe couldn't find the claude command line tool, so the setup command is on the clipboard. "
                                + "Paste it into Terminal:\n\n\(command)")
            return
        }
        codeBusy = true
        Task {
            defer { codeBusy = false }
            if codeStatus != .notConnected {
                _ = await Self.run(claude, ClaudeCodeCLI.removeArguments)
            }
            let result = await Self.run(claude, ClaudeCodeCLI.addArguments(executable: executable))
            if result.status != 0, result.output.lowercased().contains("already exists") {
                _ = await Self.run(claude, ClaudeCodeCLI.removeArguments)
                let retry = await Self.run(claude, ClaudeCodeCLI.addArguments(executable: executable))
                report(retry, done: "Kappe is connected to Claude Code. New Claude Code sessions can read your captures.")
            } else {
                report(result, done: "Kappe is connected to Claude Code. New Claude Code sessions can read your captures.")
            }
            await refreshCode()
        }
    }

    func removeCode() {
        guard let claude = ClaudeCodeCLI.find() else {
            Self.log.error("Claude Code: claude command line tool not found, nothing removed")
            notice = Notice(title: "Claude Code wasn't changed",
                            message: "Kappe couldn't find the claude command line tool. Run this in Terminal to remove Kappe:\n\nclaude mcp remove kappe")
            return
        }
        codeBusy = true
        Task {
            defer { codeBusy = false }
            let result = await Self.run(claude, ClaudeCodeCLI.removeArguments)
            report(result, done: "Kappe is no longer connected to Claude Code.")
            await refreshCode()
        }
    }

    private func report(_ result: (status: Int32, output: String), done: String) {
        if result.status == 0 {
            notice = Notice(title: "Claude Code", message: done)
        } else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            notice = Notice(title: "Claude Code didn't accept the change",
                            message: detail.isEmpty ? "claude ended with status \(result.status)." : String(detail.prefix(600)))
        }
    }

    // MARK: Claude app

    /// After the sheet's Add or Remove.
    func applyAppChange(_ change: AppChange) {
        pendingAppChange = nil
        do {
            switch change {
            case .add:
                try ClaudeDesktopConfig.add(executable: executable, at: desktopConfig)
                notice = Notice(title: "Kappe added to the Claude app",
                                message: "Quit and reopen the Claude app to start using it. A backup of the previous settings is next to the file.")
            case .remove:
                try ClaudeDesktopConfig.remove(at: desktopConfig)
                notice = Notice(title: "Kappe removed from the Claude app",
                                message: "Quit and reopen the Claude app for the change to take effect. A backup of the previous settings is next to the file.")
            }
        } catch {
            Self.log.error("Claude app settings: \(error.logSummary, privacy: .public)")
            notice = Notice(title: "The Claude app's settings weren't changed",
                            message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        appStatus = ClaudeDesktopConfig.status(at: desktopConfig, executable: executable)
    }

    // MARK: Process

    /// Runs `claude` with a usable PATH, at most 30 s; stdout and stderr together.
    nonisolated static func run(_ tool: URL, _ arguments: [String]) async -> (status: Int32, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = tool
                process.arguments = arguments
                process.environment = ClaudeCodeCLI.environment(for: tool)
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                    return
                }
                let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()
                let output = String(decoding: data, as: UTF8.self)
                log.notice("claude \(arguments.joined(separator: " "), privacy: .public): \(process.terminationStatus)")
                continuation.resume(returning: (process.terminationStatus, output))
            }
        }
    }
}
