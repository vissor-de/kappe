// SPDX-License-Identifier: GPL-3.0-or-later
// Converts an SVG to a single-page vector PDF at a given point size, using macOS's own SVG renderer.
// Usage: swift svg2pdf.swift IN.svg OUT.pdf SIZE_PT
import AppKit

let args = CommandLine.arguments
guard args.count == 4, let size = Double(args[3]) else {
    FileHandle.standardError.write(Data("usage: svg2pdf IN.svg OUT.pdf SIZE_PT\n".utf8)); exit(2)
}
guard let image = NSImage(contentsOf: URL(fileURLWithPath: args[1])) else {
    FileHandle.standardError.write(Data("cannot read SVG \(args[1])\n".utf8)); exit(1)
}
var box = CGRect(x: 0, y: 0, width: size, height: size)
guard let ctx = CGContext(URL(fileURLWithPath: args[2]) as CFURL, mediaBox: &box, nil) else { exit(1) }
ctx.beginPDFPage(nil)
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
image.draw(in: box)
NSGraphicsContext.current = nil
ctx.endPDFPage()
ctx.closePDF()
