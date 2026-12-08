// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeMCP",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KappeMCP", targets: ["KappeMCP"]),
        .executable(name: "kappe-mcp", targets: ["kappe-mcp"]),
    ],
    dependencies: [
        .package(path: "../KappeCore"),
    ],
    targets: [
        // The MCP stdio server is Kappe's own (MCPProtocol.swift, KappeMCPServer.swift): no third-party code.
        .target(name: "KappeMCP", dependencies: ["KappeCore"]),
        // Sources/kappe-mcp links to app/MCP/kappe-mcp, the Xcode target's folder.
        .executableTarget(name: "kappe-mcp", dependencies: ["KappeMCP"]),
        // Depends on kappe-mcp so the end-to-end test finds it built.
        .testTarget(name: "KappeMCPTests", dependencies: ["KappeMCP", "KappeCore", "kappe-mcp"]),
    ]
)
