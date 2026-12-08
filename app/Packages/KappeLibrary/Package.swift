// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeLibrary",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeLibrary", targets: ["KappeLibrary"])],
    dependencies: [.package(path: "../KappeCore"), .package(path: "../KappeShelf")],
    targets: [
        .target(name: "KappeLibrary", dependencies: ["KappeCore", "KappeShelf"]),
        .testTarget(name: "KappeLibraryTests", dependencies: ["KappeLibrary", "KappeCore"]),
    ]
)
