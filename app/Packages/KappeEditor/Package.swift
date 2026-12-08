// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeEditor",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeEditor", targets: ["KappeEditor"])],
    dependencies: [.package(path: "../KappeCore")],
    targets: [
        .target(name: "KappeEditor", dependencies: ["KappeCore"]),
        .testTarget(name: "KappeEditorTests", dependencies: ["KappeEditor"]),
    ]
)
