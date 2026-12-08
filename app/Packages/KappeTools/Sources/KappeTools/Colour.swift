// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// An 8-bit sRGB colour, as picked from the screen.
public struct RGBColour: Equatable, Hashable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// "#7B61FF", "7b61ff" or "#7B6" (CSS short form).
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: UInt8(v >> 16 & 0xFF), green: UInt8(v >> 8 & 0xFF), blue: UInt8(v & 0xFF))
    }

    public var rgbValue: UInt32 { UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue) }

    /// Tool-colour.png: "#7B61FF".
    public var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

    /// Tool-colour.png: "123, 97, 255".
    public var rgb: String { "\(red), \(green), \(blue)" }

    /// Hue in degrees 0..<360, saturation and lightness 0...1.
    public var hslComponents: (hue: Double, saturation: Double, lightness: Double) {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let maxV = max(r, g, b), minV = min(r, g, b)
        let l = (maxV + minV) / 2
        let d = maxV - minV
        guard d > 0 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double = switch maxV {
        case r: ((g - b) / d).truncatingRemainder(dividingBy: 6)
        case g: (b - r) / d + 2
        default: (r - g) / d + 4
        }
        h *= 60
        if h < 0 { h += 360 }
        return (h, min(1, s), l)
    }

    /// Tool-colour.png: "250, 100%, 69%".
    public var hsl: String {
        let c = hslComponents
        let h = Int(c.hue.rounded()) % 360
        return "\(h), \(Int((c.saturation * 100).rounded()))%, \(Int((c.lightness * 100).rounded()))%"
    }

    /// Tool-colour.png: ".init(red: 0.48, green: 0.38, blue: 1)".
    public var swiftUI: String {
        ".init(red: \(Self.unit(red)), green: \(Self.unit(green)), blue: \(Self.unit(blue)))"
    }

    /// 0...255 as 0...1 with at most two decimals and no trailing zeros: 1, 0.5, 0.48.
    static func unit(_ v: UInt8) -> String {
        let hundredths = Int((Double(v) / 255 * 100).rounded())
        if hundredths % 100 == 0 { return "\(hundredths / 100)" }
        let text = String(format: "%d.%02d", hundredths / 100, hundredths % 100)
        return text.hasSuffix("0") ? String(text.dropLast()) : text
    }

    public func formatted(_ format: ColourFormat) -> String {
        switch format {
        case .hex: hex
        case .rgb: rgb
        case .hsl: hsl
        case .swiftUI: swiftUI
        }
    }
}

/// The formats of Tool-colour.png. Space steps through them; the copied text is the panel's row as shown.
public enum ColourFormat: String, CaseIterable, Sendable {
    case hex, rgb, hsl, swiftUI

    /// "Click copy HEX" in the hint bar, and the row labels.
    public var title: String {
        switch self {
        case .hex: "HEX"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .swiftUI: "SwiftUI"
        }
    }

    public var next: ColourFormat {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// Recent picks, newest first, at most `limit`; picking a colour again moves it to the front.
public enum ColourHistory {
    public static let limit = 8

    public static func adding(_ colour: RGBColour, to history: [RGBColour], limit: Int = limit) -> [RGBColour] {
        Array(([colour] + history.filter { $0 != colour }).prefix(limit))
    }
}
