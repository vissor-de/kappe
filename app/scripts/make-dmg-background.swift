// SPDX-License-Identifier: GPL-3.0-or-later
// Draws the DMG window background from the brand: colours from design/tokens.json, Geist from
// app/App/Fonts, the Kappe symbol from design/app-icon. Writes background.png (1x) and
// background@2x.png into the output folder, and fails when any text would not fit its box.
// Usage: swift make-dmg-background.swift REPO_ROOT OUT_DIR
// The layout (window size, icon centres) is shared with make-dmg.sh; change both together.
import AppKit
import CoreText

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-dmg-background REPO_ROOT OUT_DIR\n".utf8)); exit(2)
}
let root = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2])

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8)); exit(1)
}

// Window and icon layout, in points. make-dmg.sh uses the same numbers.
let size = CGSize(width: 660, height: 440)
let iconSize: CGFloat = 112
let appCentre = CGPoint(x: 170, y: 194)
let applicationsCentre = CGPoint(x: 490, y: 194)
let margin: CGFloat = 32

// Colours and type from tokens.json.
guard let tokensData = try? Data(contentsOf: root.appendingPathComponent("design/tokens.json")),
      let tokens = try? JSONSerialization.jsonObject(with: tokensData) as? [String: Any],
      let light = (tokens["color"] as? [String: Any])?["light"] as? [String: String],
      let scale = (tokens["font"] as? [String: Any])?["scale"] as? [String: [String: Double]] else {
    fail("cannot read design/tokens.json")
}
func colour(_ key: String) -> NSColor {
    guard let hex = light[key], hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { fail("no colour \(key)") }
    return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                   blue: CGFloat(value & 0xFF) / 255, alpha: 1)
}

// Geist, registered for this process only.
for file in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold"] {
    let url = root.appendingPathComponent("app/App/Fonts/\(file).ttf")
    var error: Unmanaged<CFError>?
    if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { fail("cannot load \(file).ttf") }
}
struct Style { let font: NSFont; let line: CGFloat }
func style(_ name: String) -> Style {
    guard let s = scale[name], let size = s["size"], let line = s["line"], let weight = s["weight"] else { fail("no type style \(name)") }
    let face = weight >= 600 ? "Geist-SemiBold" : weight >= 500 ? "Geist-Medium" : "Geist-Regular"
    guard let font = NSFont(name: face, size: size) else { fail("font \(face) not available") }
    return Style(font: font, line: line)
}
let title = style("title"), headline = style("headline"), body = style("body")

func attributed(_ text: String, _ style: Style, _ colour: NSColor, centred: Bool) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = style.line
    paragraph.maximumLineHeight = style.line
    paragraph.alignment = centred ? .center : .left
    paragraph.lineBreakMode = .byClipping
    return NSAttributedString(string: text, attributes: [.font: style.font, .foregroundColor: colour, .paragraphStyle: paragraph])
}

/// Draws one line of text in a box and fails when it does not fit on one line.
func draw(_ text: String, _ style: Style, _ colour: NSColor, in box: CGRect, centred: Bool = false) {
    let string = attributed(text, style, colour, centred: centred)
    let width = ceil(string.size().width)
    if width > box.width { fail("\"\(text)\" is \(Int(width)) pt wide, its box \(Int(box.width)) pt") }
    string.draw(with: box, options: [.usesLineFragmentOrigin])
}

guard let symbol = NSImage(contentsOf: root.appendingPathComponent("design/app-icon/kappe-symbol-ink.svg")) else {
    fail("cannot read the Kappe symbol")
}

func render(scaleFactor: CGFloat) -> Data {
    let pixels = CGSize(width: size.width * scaleFactor, height: size.height * scaleFactor)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)?
        .retagging(with: .sRGB) else { fail("cannot make a bitmap") }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { fail("cannot draw") }
    NSGraphicsContext.current = context
    // Top-left origin, so the numbers read like the layout.
    let cg = context.cgContext
    cg.translateBy(x: 0, y: size.height)
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)

    // Background: plain Background token.
    colour("bg").setFill()
    CGRect(origin: .zero, size: size).fill()

    // Symbol and title, centred.
    let symbolSize: CGFloat = 28
    symbol.draw(in: CGRect(x: (size.width - symbolSize) / 2, y: margin, width: symbolSize, height: symbolSize),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    draw("Drag Kappe to Applications", title, colour("ink"),
         in: CGRect(x: margin, y: margin + symbolSize + 16, width: size.width - 2 * margin, height: title.line), centred: true)

    // Arrow between the two icons (Tabler arrow-right, stroke 1.75 on its 24 grid), Ink 3.
    let gapStart = appCentre.x + iconSize / 2, gapEnd = applicationsCentre.x - iconSize / 2
    let arrow: CGFloat = 56
    let unit = arrow / 24
    let origin = CGPoint(x: (gapStart + gapEnd - arrow) / 2, y: appCentre.y - arrow / 2)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * unit, y: origin.y + y * unit) }
    let path = NSBezierPath()
    path.move(to: p(5, 12)); path.line(to: p(19, 12))
    path.move(to: p(13, 18)); path.line(to: p(19, 12)); path.line(to: p(13, 6))
    path.lineWidth = 1.75 * unit * 0.75
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    colour("ink3").setStroke()
    path.stroke()

    // The one-time Open Anyway step, on a Surface card with the card's full padding.
    let padding: CGFloat = 20
    let lines = [
        "macOS blocks Kappe the first time, because it is not notarized. Click Done,",
        "then open System Settings › Privacy & Security and click Open Anyway.",
    ]
    let cardHeight = padding + headline.line + 8 + CGFloat(lines.count) * body.line + padding
    let card = CGRect(x: margin, y: size.height - margin - cardHeight, width: size.width - 2 * margin, height: cardHeight)
    // Finder writes each icon's name below it, about 22 pt; the card must stay clear of it.
    let labelBottom = appCentre.y + iconSize / 2 + 26
    if card.minY < labelBottom + 12 { fail("the card overlaps the icon labels") }
    colour("s1").setFill()
    NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
    let inner = card.insetBy(dx: padding, dy: padding)
    draw("Opening Kappe for the first time", headline, colour("ink"),
         in: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: headline.line))
    for (index, line) in lines.enumerated() {
        draw(line, body, colour("ink2"),
             in: CGRect(x: inner.minX, y: inner.minY + headline.line + 8 + CGFloat(index) * body.line,
                        width: inner.width, height: body.line))
    }

    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { fail("cannot encode PNG") }
    return png
}

try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
do {
    try render(scaleFactor: 1).write(to: out.appendingPathComponent("background.png"))
    try render(scaleFactor: 2).write(to: out.appendingPathComponent("background@2x.png"))
} catch {
    fail("cannot write the background: \(error.localizedDescription)")
}
print("Wrote \(out.path)/background.png and background@2x.png (\(Int(size.width)) × \(Int(size.height)) pt)")
