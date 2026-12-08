// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
@testable import KappeIntelligence
import KappeVision
import Testing

/// The model, mocked: returns fixed spans (or fails, or takes its time). No test calls the real model.
private struct MockRedactionModel: RedactionModel {
    var spans: [RawRedactionSpan] = []
    var delay: Duration?
    var fails = false

    struct Failed: Error {}

    func spans(in text: String) async throws -> [RawRedactionSpan] {
        if let delay { try await Task.sleep(for: delay) }
        if fails { throw Failed() }
        return spans
    }
}

/// A line at `y` (bottom-left normalised, Vision's way): 0.01 of the width per character from x = 0.1,
/// one word box per run without spaces.
private func line(_ text: String, y: CGFloat) -> TextRecognizer.Line {
    let unit: CGFloat = 0.01, height: CGFloat = 0.04
    var words: [TextRecognizer.Word] = []
    let ns = text as NSString
    var i = 0
    while i < ns.length {
        if ns.character(at: i) == 32 { i += 1; continue }
        var j = i
        while j < ns.length, ns.character(at: j) != 32 { j += 1 }
        words.append(TextRecognizer.Word(start: i, length: j - i,
                                         box: CGRect(x: 0.1 + CGFloat(i) * unit, y: y, width: CGFloat(j - i) * unit, height: height)))
        i = j
    }
    return TextRecognizer.Line(text: text, box: CGRect(x: 0.1, y: y, width: CGFloat(ns.length) * unit, height: height), words: words)
}

private func span(_ text: String, _ kind: String = "person name") -> RawRedactionSpan {
    RawRedactionSpan(text: text, kind: kind, reason: "test")
}

private func pass(_ spans: [RawRedactionSpan]) -> IntelligenceRedactionPass {
    IntelligenceRedactionPass(model: MockRedactionModel(spans: spans))
}

private func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1e-9 }

@Suite struct SpanMappingTests {
    @Test func exactMatchMapsToItsWords() async throws {
        let lines = [line("Customer: Lena Hartmann", y: 0.8)]
        let found = try await pass([span("Lena Hartmann")]).suggestions(for: lines)
        #expect(found.count == 1)
        let s = try #require(found.first)
        #expect(s.kind == .personName && s.source == .intelligence && s.text == "Lena Hartmann")
        // Characters 10…22 of the line; the box is flipped to a top-left origin.
        let box = try #require(s.boxes.first)
        #expect(near(box.minX, 0.2) && near(box.width, 0.13))
        #expect(near(box.minY, 1 - 0.84) && near(box.height, 0.04))
        // 2 pt padding in image points, as the rule-based boxes.
        let rect = try #require(s.rects(in: CGSize(width: 1000, height: 500)).first)
        #expect(near(rect.minX, 198) && near(rect.width, 134))
    }

    @Test func caseSensitiveFirstThenIgnoringCase() async throws {
        let text = [line("LENA HARTMANN approved, Lena Hartmann signed", y: 0.5)]
        let exact = try await pass([span("Lena Hartmann")]).suggestions(for: text)
        #expect(exact.map(\.text) == ["Lena Hartmann"])
        let other = [line("Signed: LENA HARTMANN", y: 0.5)]
        let loose = try await pass([span("Lena Hartmann")]).suggestions(for: other)
        #expect(loose.map(\.text) == ["LENA HARTMANN"])
    }

    @Test func acrossLineJoins() async throws {
        let lines = [line("Ship to", y: 0.9), line("Birkenallee 12", y: 0.8), line("10115 Berlin", y: 0.75)]
        for text in ["Birkenallee 12 10115 Berlin", "Birkenallee 12\n10115 Berlin"] {
            let found = try await pass([span(text, "postal address")]).suggestions(for: lines)
            #expect(found.count == 1)
            #expect(found.first?.kind == .address)
            #expect(found.first?.boxes.count == 2)
            #expect(found.first?.text == "Birkenallee 12 10115 Berlin")
        }
    }

    @Test func everyOccurrenceIsFound() async throws {
        let lines = [line("From Lena Hartmann", y: 0.8), line("To Lena Hartmann", y: 0.6)]
        let found = try await pass([span("Lena Hartmann")]).suggestions(for: lines)
        #expect(found.count == 2)
        #expect(Set(found.map(\.id)).count == 2)
    }

    @Test func unmatchedSpansAreDropped() async throws {
        let lines = [line("Customer: Lena Hartmann", y: 0.8)]
        let found = try await pass([span("Max Mustermann"), span("Lena Hartmann"), span("Hartmann, Lena")]).suggestions(for: lines)
        #expect(found.map(\.text) == ["Lena Hartmann"])
    }

    @Test func matcherEscapesPatternCharacters() {
        #expect(SpanMatcher.ranges(of: "ID (A-12)*", in: "Your ID (A-12)* here").count == 1)
        #expect(SpanMatcher.ranges(of: "   ", in: "anything").isEmpty)
    }
}

@Suite struct RedactionOverlapTests {
    @Test func ruleBasedSuggestionsWin() async throws {
        let lines = [line("Contact lena.hartmann@fennick.co today", y: 0.8), line("Born 12.03.1988", y: 0.7)]
        let ai = pass([span("lena.hartmann@fennick.co", "other personal detail"), span("12.03.1988", "other personal detail")])
        let found = await RedactionScanner(passes: [RuleBasedRedactionPass(), ai]).scan(lines)
        let email = found.filter { $0.text == "lena.hartmann@fennick.co" }
        #expect(email.count == 1)
        #expect(email.first?.kind == .email && email.first?.source == .rules)
        let birthday = found.filter { $0.text == "12.03.1988" }
        #expect(birthday.count == 1 && birthday.first?.kind == .personalDetail && birthday.first?.source == .intelligence)
    }

    @Test func mergeAddsOnlyNewPlaces() async throws {
        let lines = [line("Lena Hartmann lena@fennick.co", y: 0.8)]
        let rules = RuleBasedRedactionPass.suggestions(lines)
        let added = try await pass([span("lena@fennick.co", "other personal detail"), span("Lena Hartmann")]).suggestions(for: lines)
        let merged = RedactionScanner.merge(rules, added)
        #expect(merged.count == 2)
        #expect(merged.map(\.kind) == [.email, .personName])   // sorted in the list order of the kinds
        // Merging the same again changes nothing.
        #expect(RedactionScanner.merge(merged, added) == merged)
    }

    @Test func aFailingOrSlowModelLeavesTheRulesAlone() async throws {
        let lines = [line("Mail lena@fennick.co", y: 0.8)]
        let failing = IntelligenceRedactionPass(model: MockRedactionModel(fails: true))
        let found = await RedactionScanner(passes: [RuleBasedRedactionPass(), failing]).scan(lines)
        #expect(found.map(\.kind) == [.email])
        let slow = IntelligenceRedactionPass(model: MockRedactionModel(spans: [span("Lena")], delay: .seconds(5)), timeout: .milliseconds(50))
        await #expect(throws: NamingQueue.Failure.self) { try await slow.suggestions(for: lines) }
    }
}

@Suite struct RedactionOutputValidationTests {
    @Test func emptyOutput() async throws {
        #expect(RedactionPrompt.validate([]).isEmpty)
        let found = try await pass([]).suggestions(for: [line("Lena Hartmann", y: 0.5)])
        #expect(found.isEmpty)
    }

    @Test func dropsEmptyTextAndUnknownKinds() {
        let valid = RedactionPrompt.validate([
            span(""), span("   \n"),
            span("Fennick", "company name"), span("Checkout", "ui label"), span("Lena", ""),
            span("  Lena Hartmann ", "Person Name"),
            span("Lena Hartmann", "person name"),             // duplicate
            span("Birkenallee 12", "postal address"),
            span("AB123456", "other personal detail"),
        ])
        #expect(valid.map(\.text) == ["Lena Hartmann", "Birkenallee 12", "AB123456"])
        #expect(valid.map(\.kind) == [.personName, .address, .personalDetail])
    }

    @Test func capsTheNumberOfSpans() {
        let many = (0..<100).map { span("Name \($0)") }
        #expect(RedactionPrompt.validate(many).count == RedactionPrompt.maxSpans)
    }

    @Test func emptyTextIsNotSent() async throws {
        // A model that would fail proves it is never asked.
        let found = try await IntelligenceRedactionPass(model: MockRedactionModel(fails: true)).suggestions(for: [])
        #expect(found.isEmpty)
    }

    @Test func longTextIsCutAtALineBreak() {
        let text = (0..<400).map { "Line number \($0)" }.joined(separator: "\n")
        let sent = RedactionPrompt.text(text)
        #expect(sent.count <= RedactionPrompt.maxCharacters)
        #expect(text.hasPrefix(sent))
        #expect(text.dropFirst(sent.count).first == "\n")
        #expect(RedactionPrompt.text("short") == "short")
    }

    @Test func instructionsKeepToPeople() {
        let i = RedactionPrompt.instructions
        for phrase in ["product names", "company names", "UI labels", "public places", "code identifiers", "When unsure, leave it out"] {
            #expect(i.contains(phrase))
        }
    }
}
