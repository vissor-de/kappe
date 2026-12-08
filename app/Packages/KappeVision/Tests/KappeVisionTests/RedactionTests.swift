// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Foundation
@testable import KappeVision
import Testing

/// The matched text of every match of `kind`.
private func found(_ kind: RedactionKind, in text: String) -> [String] {
    SecretDetectors.detect(in: text).filter { $0.kind == kind }.map { (text as NSString).substring(with: $0.range) }
}

@Suite struct SecretDetectorTests {
    @Test func emails() {
        #expect(found(.email, in: "Contact: lena.hartmann@fennick.co, thanks") == ["lena.hartmann@fennick.co"])
        #expect(found(.email, in: "ops+alerts@mail.example.org.") == ["ops+alerts@mail.example.org"])
        #expect(found(.email, in: "not an email: name@localhost or @handle").isEmpty)
    }

    @Test func phoneNumbers() {
        #expect(found(.phone, in: "Call +49 89 1234567 today").count == 1)
        #expect(found(.phone, in: "Support (415) 555-0132").count == 1)
        #expect(found(.phone, in: "Version 2, build 14").isEmpty)
    }

    @Test func streetAddresses() {
        #expect(found(.address, in: "Ship to 1 Infinite Loop, Cupertino, CA 95014").count == 1)
        #expect(found(.address, in: "Nothing to see here").isEmpty)
    }

    @Test func cardsNeedLuhn() {
        #expect(SecretDetectors.luhn("4111111111111111"))
        #expect(!SecretDetectors.luhn("4111111111111112"))
        #expect(found(.card, in: "Card 4111 1111 1111 1111 exp 04/29") == ["4111 1111 1111 1111"])
        #expect(found(.card, in: "4242-4242-4242-4242") == ["4242-4242-4242-4242"])
        #expect(found(.card, in: "Amex 378282246310005") == ["378282246310005"])
        #expect(found(.card, in: "Card 4111 1111 1111 1112").isEmpty)
        #expect(found(.card, in: "Order 411111111111").isEmpty)   // 12 digits
    }

    @Test func ibansNeedCountryLengthAndMod97() {
        #expect(SecretDetectors.ibanChecksum("DE89370400440532013000"))
        #expect(!SecretDetectors.ibanChecksum("DE89370400440532013001"))
        #expect(found(.iban, in: "IBAN DE89 3704 0044 0532 0130 00 BIC COBADEFFXXX") == ["DE89 3704 0044 0532 0130 00"])
        #expect(found(.iban, in: "GB82WEST12345698765432") == ["GB82WEST12345698765432"])
        #expect(found(.iban, in: "DE89 3704 0044 0532 0130 01").isEmpty)   // checksum
        #expect(found(.iban, in: "DE89 3704 0044 0532 0130").isEmpty)      // too short for DE
        #expect(found(.iban, in: "ZZ89 3704 0044 0532 0130 00").isEmpty)   // no such country
        // Not also a card number.
        #expect(found(.card, in: "DE89 3704 0044 0532 0130 00").isEmpty)
    }

    @Test func prefixedKeys() {
        let keys = [
            "sk-ant-api03-Zx8kQ2mN7vL4pR9tW1yC6bH3",
            "sk-proj-a8F3kL0pQ7zX2mN5vB9cR4tY",
            "ghp_aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6",
            "gho_aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6",
            "github_pat_11ABCDEFG0aB3dE6gH9jK2_mN5pQ8sT1vW4yZ7b",
            "AKIAIOSFODNN7EXAMPLE",
            "xoxb-1234567890-abcdefghij",
            "xoxp-1234567890-abcdefghij",
            "AIzaSyA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q",
            "glpat-aB3dE6gH9jK2mN5pQ8sT",
        ]
        for key in keys {
            #expect(found(.apiKey, in: "token: \(key) end") == [key], "\(key)")
        }
        #expect(found(.apiKey, in: "sk-short and ghp_tooShort").isEmpty)
    }

    @Test func jsonWebTokensNeedAJSONHeader() {
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        #expect(found(.apiKey, in: "Authorization: Bearer \(jwt)") == [jwt])
        #expect(SecretDetectors.jsonWebTokens("headerpart.payloadpart.signaturepart").isEmpty)
        #expect(SecretDetectors.jsonWebTokens("www.example.com and 1.2.3").isEmpty)
    }

    @Test func privateKeyBlock() {
        let block = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAu1SU1LfVLPHCozMxH2Mo\n4lgOEePzNm0tRgeLezV6ffAt0gunVTLw\n-----END RSA PRIVATE KEY-----"
        #expect(found(.privateKey, in: "key:\n" + block + "\ndone") == [block])
        #expect(found(.privateKey, in: "-----BEGIN OPENSSH PRIVATE KEY-----").count == 1)
        #expect(found(.privateKey, in: "-----BEGIN PUBLIC KEY-----").isEmpty)
    }

    @Test func entropyThreshold() {
        #expect(SecretDetectors.shannonEntropy("abcd") == 2)
        #expect(SecretDetectors.shannonEntropy("aaaa") == 0)
        #expect(SecretDetectors.isHighEntropy("aZ3kP9xQ2mL7vN4bR8tW1yC6"))
        #expect(found(.apiKey, in: "secret aZ3kP9xQ2mL7vN4bR8tW1yC6 here") == ["aZ3kP9xQ2mL7vN4bR8tW1yC6"])
        // Mixed classes but repetitive: entropy 1.58.
        #expect(!SecretDetectors.isHighEntropy("aaBB11aaBB11aaBB11aaBB"))
        // Too short, however random.
        #expect(!SecretDetectors.isHighEntropy("aZ3kP9xQ2mL7vN4bR8t"))
        // Hex digests and UUIDs: two classes, or not random enough.
        #expect(!SecretDetectors.isHighEntropy("3f786850e387550fdab836ed7e6dc881de23001b"))
        #expect(found(.apiKey, in: "id 550e8400-e29b-41d4-a716-446655440000").isEmpty)
        // Words without digits.
        #expect(!SecretDetectors.isHighEntropy("ThisIsAVeryLongCamelCaseIdentifier"))
    }

    @Test func ipv4() {
        #expect(found(.ipAddress, in: "Server 192.168.1.20 is up.") == ["192.168.1.20"])
        #expect(found(.ipAddress, in: "999.1.1.1 and 1.2.3 and 1.2.3.4.5 and 10.0.0.256").isEmpty)
    }

    @Test func ipv6() {
        #expect(found(.ipAddress, in: "from 2001:db8:85a3::8a2e:370:7334 ok") == ["2001:db8:85a3::8a2e:370:7334"])
        #expect(found(.ipAddress, in: "fe80:0:0:0:1ff:fe23:4567:890a") == ["fe80:0:0:0:1ff:fe23:4567:890a"])
        #expect(SecretDetectors.isIPv6("2001:db8::1"))
        #expect(!SecretDetectors.isIPv6("::1"))
        #expect(found(.ipAddress, in: "at 10:30:15, std::map, ::1, 00:1a:2b:3c:4d:5e").isEmpty)
    }

    @Test func linksWithSecrets() {
        #expect(found(.secretLink, in: "postgres://admin:hunter22@db.example.com:5432/app") == ["admin:hunter22"])
        #expect(found(.secretLink, in: "https://api.example.com/v1/items?token=abc123def&page=2") == ["abc123def"])
        #expect(found(.secretLink, in: "https://maps.example.com/?api_key=Q1w2E3r4&x=1") == ["Q1w2E3r4"])
        #expect(found(.secretLink, in: "https://example.com/?client_secret=s3cr3tvalue") == ["s3cr3tvalue"])
        #expect(found(.secretLink, in: "https://example.com/docs?page=2&sort=asc").isEmpty)
        #expect(found(.secretLink, in: "https://example.com/?token=ab").isEmpty)   // too short to be one
    }

    @Test func overlapsKeepTheSpecificKind() {
        let matches = SecretDetectors.detect(in: "Card 4111 1111 1111 1111")
        #expect(matches.map(\.kind) == [.card])
    }

    @Test func plainTextHasNothing() {
        #expect(SecretDetectors.detect(in: "Checkout flow, step 3. Total updates here. Version 2.4 released today.").isEmpty)
    }
}

@Suite struct RedactionGeometryTests {
    /// "Email: lena@x.co": "Email:" covers x 0.10…0.30, "lena@x.co" x 0.35…0.80.
    private let line = TextRecognizer.Line(
        text: "Email: lena@x.co", box: CGRect(x: 0.1, y: 0.5, width: 0.7, height: 0.1),
        words: [
            TextRecognizer.Word(start: 0, length: 6, box: CGRect(x: 0.10, y: 0.5, width: 0.20, height: 0.1)),
            TextRecognizer.Word(start: 7, length: 9, box: CGRect(x: 0.35, y: 0.5, width: 0.45, height: 0.1)),
        ])

    @Test func narrowsToTheMatchedWord() throws {
        let box = try #require(RedactionGeometry.box(for: NSRange(location: 7, length: 9), in: line))
        #expect(abs(box.minX - 0.35) < 1e-9 && abs(box.width - 0.45) < 1e-9)
        #expect(box.minY == 0.5 && box.height == 0.1)
    }

    @Test func cutsAPartlyCoveredWord() throws {
        // "x.co": characters 5…9 of the 9 in "lena@x.co".
        let box = try #require(RedactionGeometry.box(for: NSRange(location: 12, length: 4), in: line))
        #expect(abs(box.minX - (0.35 + 0.45 * 5 / 9)) < 1e-9)
        #expect(abs(box.maxX - 0.80) < 1e-9)
    }

    @Test func spansWords() throws {
        let box = try #require(RedactionGeometry.box(for: NSRange(location: 0, length: 16), in: line))
        #expect(abs(box.minX - 0.10) < 1e-9 && abs(box.maxX - 0.80) < 1e-9)
        #expect(RedactionGeometry.box(for: NSRange(location: 6, length: 1), in: line) == nil)   // the space
    }

    @Test func withoutWordsCutsTheLine() throws {
        let bare = TextRecognizer.Line(text: "abcdefghij", box: CGRect(x: 0, y: 0, width: 1, height: 0.1))
        let box = try #require(RedactionGeometry.box(for: NSRange(location: 5, length: 5), in: bare))
        #expect(abs(box.minX - 0.5) < 1e-9 && abs(box.width - 0.5) < 1e-9)
    }

    @Test func paddingAndClipping() {
        let size = CGSize(width: 200, height: 100)
        #expect(RedactionGeometry.rect(CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1), imageSize: size)
            == CGRect(x: 98, y: 48, width: 24, height: 14))
        // At the edge the padding stops at the image.
        #expect(RedactionGeometry.rect(CGRect(x: 0, y: 0, width: 0.1, height: 0.1), imageSize: size)
            == CGRect(x: 0, y: 0, width: 22, height: 12))
        let flipped = RedactionGeometry.flipped(CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        #expect(abs(flipped.minY - 0.4) < 1e-9 && flipped.minX == 0.1 && flipped.height == 0.4)
    }
}

@Suite struct RedactionPassTests {
    @Test func ruleBasedPassNarrowsAndFlips() {
        let lines = [
            TextRecognizer.Line(text: "Email: lena@x.co", box: CGRect(x: 0.1, y: 0.8, width: 0.7, height: 0.1),
                                words: [TextRecognizer.Word(start: 0, length: 6, box: CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1)),
                                        TextRecognizer.Word(start: 7, length: 9, box: CGRect(x: 0.35, y: 0.8, width: 0.45, height: 0.1))]),
            TextRecognizer.Line(text: "Nothing here", box: CGRect(x: 0.1, y: 0.6, width: 0.5, height: 0.1)),
        ]
        let suggestions = RuleBasedRedactionPass.suggestions(lines)
        #expect(suggestions.count == 1)
        let s = suggestions[0]
        #expect(s.kind == .email && s.text == "lena@x.co" && s.source == .rules)
        // Top-left origin: 1 − (0.8 + 0.1).
        #expect(s.boxes.count == 1)
        #expect(abs(s.boxes[0].minX - 0.35) < 1e-9 && abs(s.boxes[0].minY - 0.1) < 1e-9)
        // Padded 2 pt in a 1000 × 500 point image.
        let rect = s.rects(in: CGSize(width: 1000, height: 500))[0]
        #expect(abs(rect.minX - 348) < 1e-6 && abs(rect.minY - 48) < 1e-6 && abs(rect.width - 454) < 1e-6 && abs(rect.height - 54) < 1e-6)
    }

    @Test func matchOverTwoLinesGetsABoxPerLine() {
        let lines = [
            TextRecognizer.Line(text: "-----BEGIN RSA PRIVATE KEY-----", box: CGRect(x: 0, y: 0.8, width: 0.6, height: 0.05)),
            TextRecognizer.Line(text: "MIIEowIBAAKCAQEAu1SU1LfVLPHCozMxH2Mo", box: CGRect(x: 0, y: 0.7, width: 0.6, height: 0.05)),
        ]
        let s = RuleBasedRedactionPass.suggestions(lines)
        #expect(s.count == 1)
        #expect(s.first?.kind == .privateKey && s.first?.boxes.count == 2)
    }

    @Test func fingerprintIsStableAndHidesTheText() {
        let a = RedactionSuggestion(kind: .email, text: "lena@x.co", boxes: [CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.05)], source: .rules)
        let b = RedactionSuggestion(kind: .email, text: "lena@x.co", boxes: [CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.05)], source: .rules)
        let elsewhere = RedactionSuggestion(kind: .email, text: "lena@x.co", boxes: [CGRect(x: 0.5, y: 0.2, width: 0.3, height: 0.05)], source: .rules)
        #expect(a.id == b.id && a.id != elsewhere.id)
        #expect(a.id.count == 16 && !a.id.contains("lena"))
    }

    /// Phase 10's pass returns the same type; a suggestion for a place already covered is dropped.
    @Test func scannerMergesPasses() async {
        struct StubPass: RedactionPass {
            let result: [RedactionSuggestion]
            func suggestions(for lines: [TextRecognizer.Line]) async throws -> [RedactionSuggestion] { result }
        }
        let rules = RedactionSuggestion(kind: .address, text: "1 Main St", boxes: [CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05)], source: .rules)
        let same = RedactionSuggestion(kind: .address, text: "1 Main St", boxes: [CGRect(x: 0.11, y: 0.5, width: 0.3, height: 0.05)], source: .intelligence)
        let name = RedactionSuggestion(kind: .personName, text: "Sam Doe", boxes: [CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)], source: .intelligence)
        let email = RedactionSuggestion(kind: .email, text: "a@b.co", boxes: [CGRect(x: 0.1, y: 0.9, width: 0.2, height: 0.05)], source: .rules)
        let scanner = RedactionScanner(passes: [StubPass(result: [rules, email]), StubPass(result: [same, name])])
        let result = await scanner.scan([])
        #expect(result.map(\.kind) == [.email, .address, .personName])
        #expect(result.first { $0.kind == .address }?.source == .rules)
    }

    @Test func bannerSummary() {
        #expect(RedactionKind.summary([(.email, 1), (.address, 1)]) == "an email and a street address")
        #expect(RedactionKind.summary([(.email, 2), (.iban, 1), (.apiKey, 1)]) == "2 emails, an IBAN and an API key")
        #expect(RedactionKind.summary([(.card, 1)]) == "a card number")
    }
}

@Suite struct OCRCacheTests {
    @Test func storesAndInvalidatesWhenTheFileChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-ocr-\(UUID().uuidString)", isDirectory: true)
        let cache = OCRCache(directory: dir.appendingPathComponent("ocr", isDirectory: true))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("capture.png")
        try Data("one".utf8).write(to: source)
        let id = UUID()
        let lines = [TextRecognizer.Line(text: "hello", box: CGRect(x: 0, y: 0, width: 0.5, height: 0.1),
                                         words: [TextRecognizer.Word(start: 0, length: 5, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.1))])]
        #expect(cache.lines(id: id, source: source) == nil)
        try cache.store(lines, id: id, source: source)
        #expect(cache.lines(id: id, source: source) == lines)
        try Data("changed".utf8).write(to: source)
        #expect(cache.lines(id: id, source: source) == nil)
    }

    /// Entries from before strip reading (version 1) are read again.
    @Test func olderEntriesAreReadAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-ocr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = OCRCache(directory: dir.appendingPathComponent("ocr", isDirectory: true))
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("capture.png")
        try Data("one".utf8).write(to: source)
        let id = UUID()
        let stamp = try #require(OCRCache.stamp(source))
        let old = OCRCache.Entry(version: 1, size: stamp.size, modified: stamp.modified, lines: [.init(text: "old", box: .zero)])
        try JSONEncoder().encode(old).write(to: cache.url(id: id))
        #expect(OCRCache.version == 2)
        #expect(cache.lines(id: id, source: source) == nil)
    }

    /// A 10,000 px tall capture through the cache: an email near the bottom is found at full resolution,
    /// its redaction box where the email is in the whole image; the stored entry holds the same lines.
    @Test func tallCaptureRedactsAtTheRightPlace() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kappe-ocr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cache = OCRCache(directory: dir.appendingPathComponent("ocr", isDirectory: true))
        let width = 1400, height = 10_000, emailTop = 9_100
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let font = NSFont.systemFont(ofSize: 40)
        let lineHeight = Int(font.ascender - font.descender)
        ("Quarterly notes for Brannow" as NSString).draw(at: NSPoint(x: 40, y: height - 300 - lineHeight),
                                                        withAttributes: [.font: font, .foregroundColor: NSColor.black])
        ("Send the invoice to billing@example.com today" as NSString).draw(at: NSPoint(x: 40, y: height - emailTop - lineHeight),
                                                                          withAttributes: [.font: font, .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let image = ctx.makeImage()!
        let source = dir.appendingPathComponent("capture.png")
        try Data("png".utf8).write(to: source)

        let id = UUID()
        let lines = try cache.lines(id: id, source: source, image: image)
        #expect(cache.lines(id: id, source: source) == lines)
        let email = try #require(RuleBasedRedactionPass.suggestions(lines).first { $0.kind == .email })
        let box = try #require(email.boxes.first) // normalised, origin top left
        let middle = box.midY * Double(height)
        #expect(abs(middle - Double(emailTop + lineHeight / 2)) < 25, "email box middle at \(middle)")
        #expect(box.height * Double(height) < 80)
    }
}

@Suite struct RedactionOnRenderedTextTests {
    /// Vision's word boxes: the email's box covers the address, not the whole line.
    @Test func emailBoxIsNarrowerThanItsLine() throws {
        let width = 1400, height = 200
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ("Send the invoice to billing@example.com today" as NSString)
            .draw(at: NSPoint(x: 40, y: 70), withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let lines = try TextRecognizer.recognizeLines(ctx.makeImage()!)
        let line = try #require(lines.first { $0.text.contains("@") })
        #expect(line.words.count >= 5)
        let email = try #require(RuleBasedRedactionPass.suggestions(lines).first { $0.kind == .email })
        let box = try #require(email.boxes.first)
        let lineBox = RedactionGeometry.flipped(line.box)
        #expect(box.width < lineBox.width * 0.6)
        #expect(box.minX > lineBox.minX + lineBox.width * 0.3)
    }
}

@Suite struct ForegroundLabelMapTests {
    /// 4 × 2 cells: instance 1 on the left two columns of the top row, instance 2 bottom right.
    private let labels: [UInt8] = [1, 1, 0, 0,
                                   0, 0, 0, 2]

    @Test func labelUnderAPoint() {
        #expect(ForegroundInstances.label(at: CGPoint(x: 0.1, y: 0.2), labels: labels, width: 4, height: 2) == 1)
        #expect(ForegroundInstances.label(at: CGPoint(x: 0.9, y: 0.9), labels: labels, width: 4, height: 2) == 2)
        #expect(ForegroundInstances.label(at: CGPoint(x: 0.6, y: 0.2), labels: labels, width: 4, height: 2) == nil)
        #expect(ForegroundInstances.label(at: CGPoint(x: 1.2, y: 0.2), labels: labels, width: 4, height: 2) == nil)
    }

    @Test func boxesPerInstance() {
        let boxes = ForegroundInstances.boxes(labels: labels, width: 4, height: 2)
        #expect(boxes[1] == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        #expect(boxes[2] == CGRect(x: 0.75, y: 0.5, width: 0.25, height: 0.5))
        #expect(boxes[0] == nil)
    }

    @Test func personalDetailKind() {
        #expect(RedactionKind.personalDetail.title == "Personal detail")
        #expect(RedactionKind.summary([(.personName, 1), (.personalDetail, 2)]) == "a name and 2 personal details")
    }
}

@Suite struct OCRCachePruneTests {
    @Test func entriesOfDeletedCapturesGo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cache = OCRCache(directory: dir)
        let live = UUID(), gone = UUID()
        for id in [live, gone] { try Data("{}".utf8).write(to: cache.url(id: id)) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("stray.json"))
        #expect(cache.prune(keeping: [live]) == 2)
        #expect(FileManager.default.fileExists(atPath: cache.url(id: live).path))
        #expect(!FileManager.default.fileExists(atPath: cache.url(id: gone).path))
    }
}
