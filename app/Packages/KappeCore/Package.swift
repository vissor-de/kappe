// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeCore", targets: ["KappeCore"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        .target(name: "KappeCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "KappeCoreTests", dependencies: ["KappeCore"]),
    ]
)
