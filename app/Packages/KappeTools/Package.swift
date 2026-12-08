// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeTools",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeTools", targets: ["KappeTools"])],
    targets: [
        .target(name: "KappeTools"),
        .testTarget(name: "KappeToolsTests", dependencies: ["KappeTools"]),
    ]
)
