// SPDX-License-Identifier: GPL-3.0-or-later
// Renders the app icon PNGs from design/app-icon/kappe-app-icon.svg with macOS's own SVG renderer:
// every size of App/Assets.xcassets/AppIcon.appiconset and design/app-icon/kappe-app-icon-1024.png.
// Usage: swift app/scripts/make-app-icon.swift [OUT.png SIZE]   (no arguments: the whole set)
//
// Geometry (design/tokens.md): body 824 on the 1024 grid, inset 100. The symbol is drawn at 680 (scale 3.4)
// and placed so the centre of its ring (94,108 in its 200 viewBox) is the centre of the body (512,512):
// x = 512 - 94 * 3.4 = 192.4, y = 512 - 108 * 3.4 = 144.8. The dot keeps its place relative to the ring.
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let svgURL = root.appendingPathComponent("design/app-icon/kappe-app-icon.svg")
guard let image = NSImage(contentsOf: svgURL) else {
    FileHandle.standardError.write(Data("cannot read \(svgURL.path)\n".utf8)); exit(1)
}

func render(_ pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { exit(1) }
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    NSColor.clear.set()
    NSRect(x: 0, y: 0, width: pixels, height: pixels).fill(using: .copy)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try data.write(to: url)
}

let args = CommandLine.arguments
if args.count == 3, let size = Int(args[2]) {
    try render(size, to: URL(fileURLWithPath: args[1]))
    exit(0)
}
let set = root.appendingPathComponent("app/App/Assets.xcassets/AppIcon.appiconset")
for points in [16, 32, 128, 256, 512] {
    try render(points, to: set.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(points * 2, to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try render(1024, to: root.appendingPathComponent("design/app-icon/kappe-app-icon-1024.png"))
print("Rendered AppIcon.appiconset (10 sizes) and design/app-icon/kappe-app-icon-1024.png")
