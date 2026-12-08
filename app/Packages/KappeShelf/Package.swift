// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeShelf",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeShelf", targets: ["KappeShelf"])],
    dependencies: [.package(path: "../KappeCore")],
    targets: [
        .target(name: "KappeShelf", dependencies: ["KappeCore"]),
        .testTarget(name: "KappeShelfTests", dependencies: ["KappeShelf", "KappeCore"]),
    ]
)
