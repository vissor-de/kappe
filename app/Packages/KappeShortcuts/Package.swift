// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeShortcuts",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeShortcuts", targets: ["KappeShortcuts"])],
    targets: [
        .target(name: "KappeShortcuts"),
        .testTarget(name: "KappeShortcutsTests", dependencies: ["KappeShortcuts"]),
    ]
)
