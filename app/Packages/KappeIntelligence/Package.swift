// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

/// Apple Intelligence (FoundationModels, macOS 27): automatic names and descriptions, Ask your library,
/// the smarter redaction pass.
/// Kappe's minimum stays macOS 14: every FoundationModels call is behind `#available(macOS 27, *)` and the
/// app weak-links the framework (project.yml).
let package = Package(
    name: "KappeIntelligence",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeIntelligence", targets: ["KappeIntelligence"])],
    dependencies: [.package(path: "../KappeCore"), .package(path: "../KappeVision")],
    targets: [
        .target(name: "KappeIntelligence", dependencies: ["KappeCore", "KappeVision"]),
        .testTarget(name: "KappeIntelligenceTests", dependencies: ["KappeIntelligence", "KappeCore", "KappeVision"]),
    ]
)
