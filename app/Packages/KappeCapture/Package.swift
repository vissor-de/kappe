// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "KappeCapture",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KappeCapture", targets: ["KappeCapture"])],
    dependencies: [.package(path: "../KappeCore")],
    targets: [
        .target(name: "KappeCapture", dependencies: ["KappeCore"]),
        .testTarget(name: "KappeCaptureTests", dependencies: ["KappeCapture", "KappeCore"]),
    ]
)
