// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeAI",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeAI", targets: ["KappeAI"])],
    dependencies: [.package(path: "../KappeCore")],
    targets: [
        .target(name: "KappeAI", dependencies: ["KappeCore"]),
        .testTarget(name: "KappeAITests", dependencies: ["KappeAI", "KappeCore"]),
    ]
)
