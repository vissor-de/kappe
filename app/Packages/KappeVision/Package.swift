// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeVision",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeVision", targets: ["KappeVision"])],
    dependencies: [.package(path: "../KappeCore")],
    targets: [
        .target(name: "KappeVision", dependencies: ["KappeCore"]),
        .testTarget(name: "KappeVisionTests", dependencies: ["KappeVision", "KappeCore"]),
    ]
)
