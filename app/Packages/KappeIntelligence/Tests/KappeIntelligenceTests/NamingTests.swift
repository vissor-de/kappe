// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import KappeCore
@testable import KappeIntelligence
import Testing

private let utc = TimeZone(identifier: "UTC")!
/// 2026-12-07 11:05:32 UTC, a Monday.
private let monday = Date(timeIntervalSince1970: 1_796_641_532)

@Suite struct PromptTests {
    @Test func contextFieldsAndText() {
        let input = NamingInput(text: "Sign in\n\n   Email   address\nPassword", appName: "Brannow", capturedAt: monday)
        let text = NamingPrompt.text(for: input, hasImage: false, timeZone: utc)
        #expect(text.contains("App: Brannow"))
        #expect(text.contains("Captured: 2026-12-07 11:05 (Monday)"))
        #expect(text.contains("Sign in\nEmail address\nPassword"))
        #expect(text.hasPrefix("Name and describe a screenshot from its recognised text."))
        #expect(NamingPrompt.text(for: input, hasImage: true, timeZone: utc).hasPrefix("Name and describe the attached screenshot."))
    }

    @Test func unknownAppAndNoText() {
        let text = NamingPrompt.text(for: NamingInput(text: "  \n ", appName: "  ", capturedAt: monday), hasImage: true, timeZone: utc)
        #expect(text.contains("App: unknown"))
        #expect(text.contains("No text was recognised on the screen."))
        #expect(!text.contains("\"\"\""))
    }

    @Test func textIsCutAt1500Characters() {
        let long = String(repeating: "abcdefghij", count: 400)   // 4000
        #expect(NamingPrompt.truncated(long).count == 1500)
        let input = NamingInput(text: long + "TAIL", appName: nil, capturedAt: monday)
        let text = NamingPrompt.text(for: input, hasImage: false, timeZone: utc)
        #expect(!text.contains("TAIL"))
        #expect(NamingPrompt.truncated("short") == "short")
    }

    @Test func instructionsAreStrict() {
        #expect(NamingPrompt.instructions.contains("Never invent names, numbers, dates or facts"))
        #expect(NamingPrompt.instructions.contains("Settings window with two toggles"))
    }

    @Test func imageIsDownscaledTo768() throws {
        let url = try writeImage(width: 3000, height: 1500)
        let image = try #require(NamingPrompt.image(at: url))
        #expect(max(image.width, image.height) == 768)
    }
}

@Suite struct ValidatorTests {
    @Test func titleCleanup() {
        #expect(NamingValidator.title("\"Checkout Flow With Saved Card.\"") == "Checkout flow with saved card")
        #expect(NamingValidator.title("“Settings window with two toggles”") == "Settings window with two toggles")
        #expect(NamingValidator.title("login form for GitHub account.") == "Login form for GitHub account")
        #expect(NamingValidator.title("API Keys Page In Dashboard") == "API keys page in dashboard")
        #expect(NamingValidator.title("Today’s calendar in Fantastical") == "Today’s calendar in Fantastical")
    }

    @Test func titleWordCount() {
        #expect(NamingValidator.title("Settings") == nil)
        #expect(NamingValidator.title("Two words") == nil)
        #expect(NamingValidator.title("Three short words") == "Three short words")
        // Cut to seven words; a joining word at the end goes.
        #expect(NamingValidator.title("Pull request review with comments and the failing checks") == "Pull request review with comments")
        #expect(NamingValidator.title("One two three four five six seven eight") == "One two three four five six seven")
        #expect(NamingValidator.title("Only the and") == nil)
        #expect(NamingValidator.title("First line title here\nsecond line") == "First line title here")
    }

    @Test func descriptionCleanup() throws {
        #expect(NamingValidator.description("  \"a settings window with two toggles\" ") == "A settings window with two toggles.")
        #expect(NamingValidator.description("One. Two. Three.") == "One. Two.")
        #expect(NamingValidator.description("") == nil)
        let long = String(repeating: "word ", count: 60)   // 300 chars, one sentence
        let cut = try #require(NamingValidator.description(long))
        #expect(cut.count <= 220 && cut.hasSuffix("…"))
        let first = "A " + String(repeating: "b", count: 150) + "."
        let second = " Second sentence " + String(repeating: "c", count: 80) + "."
        #expect(NamingValidator.description(first + second) == first)   // both would pass 220
    }

    @Test func validateRejects() {
        #expect(throws: NamingValidator.Failure.self) { try NamingValidator.validate(RawNaming(title: "Hi", description: "A page.")) }
        #expect(throws: NamingValidator.Failure.self) { try NamingValidator.validate(RawNaming(title: "A good title", description: " ")) }
        #expect((try? NamingValidator.validate(RawNaming(title: "A good title", description: "A page"))) ==
                Naming(title: "A good title", description: "A page."))
    }
}

@Suite struct FileNameTests {
    @Test func sanitize() {
        #expect(CaptureFileName.sanitize("Invoice 4/12: paid") == "Invoice 4-12- paid")
        #expect(CaptureFileName.sanitize("..hidden name") == "hidden name")
        #expect(CaptureFileName.sanitize("What? \"quoted\" <tag>") == "What quoted tag")
        #expect(CaptureFileName.sanitize("tab\there\nnewline") == "tab here newline")
        #expect(CaptureFileName.sanitize(" ... ") == nil)
        let long = String(repeating: "word ", count: 30)
        let safe = CaptureFileName.sanitize(long)!
        #expect(safe.count <= 80 && !safe.hasSuffix(" "))
        #expect(CaptureFileName.sanitize(String(repeating: "x", count: 100))!.count == 80)
    }

    @Test func baseAndKappeNames() {
        #expect(CaptureFileName.base(title: "Checkout flow, step 3", date: monday, timeZone: utc) == "Checkout flow, step 3 2026-12-07 at 11.05.32")
        #expect(CaptureFileName.isKappeName("Kappe 2026-12-07 at 11.05.32.png", date: monday, timeZone: utc))
        #expect(CaptureFileName.isKappeName("Kappe 2026-12-07 at 11.05.32 2.jpg", date: monday, timeZone: utc))
        #expect(CaptureFileName.isKappeName("Login form 2026-12-07 at 11.05.32.png", date: monday, timeZone: utc))
        #expect(!CaptureFileName.isKappeName("My screenshot.png", date: monday, timeZone: utc))
        #expect(!CaptureFileName.isKappeName("Kappe 2026-12-07 at 11.05.33.png", date: monday, timeZone: utc))
    }

    @Test func collisions() {
        let dir = URL(fileURLWithPath: "/x")
        let taken: Set<String> = ["/x/A b c 2026.png", "/x/A b c 2026 2.png"]
        #expect(CaptureFileName.available(base: "A b c 2026", fileExtension: "png", in: dir, exists: { taken.contains($0.path) }) == "A b c 2026 3.png")
        // The capture's own name is free for itself.
        #expect(CaptureFileName.available(base: "A b c 2026", fileExtension: "png", in: dir, current: "A b c 2026.png",
                                          exists: { taken.contains($0.path) }) == "A b c 2026.png")
    }
}

@Suite struct BackfillPolicyTests {
    @Test func powerRule() {
        #expect(BackfillPolicy.allows(power: PowerState(onPower: true, batteryLevel: 0.05), overlayOpen: false))
        #expect(BackfillPolicy.allows(power: PowerState(onPower: false, batteryLevel: 0.31), overlayOpen: false))
        #expect(!BackfillPolicy.allows(power: PowerState(onPower: false, batteryLevel: 0.30), overlayOpen: false))
        #expect(!BackfillPolicy.allows(power: PowerState(onPower: false, batteryLevel: 0.12), overlayOpen: false))
        #expect(BackfillPolicy.allows(power: PowerState(onPower: true, batteryLevel: nil), overlayOpen: false))
        #expect(!BackfillPolicy.allows(power: PowerState(onPower: true, batteryLevel: 1), overlayOpen: true))
    }
}

// MARK: Helpers

func writeImage(width: Int, height: Int, to url: URL? = nil) throws -> URL {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let target = url ?? tempDirectory().appendingPathComponent("image.png")
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ImageDownscale.pngData(ctx.makeImage()!)!.write(to: target)
    return target
}

func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-intel-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
