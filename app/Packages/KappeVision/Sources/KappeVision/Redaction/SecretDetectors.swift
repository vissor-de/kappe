// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// One private item found in a text: its kind and UTF-16 range.
public struct SecretMatch: Equatable, Sendable {
    public let kind: RedactionKind
    public let range: NSRange

    public init(kind: RedactionKind, range: NSRange) {
        self.kind = kind
        self.range = range
    }
}

/// The rule-based detectors of smart redaction. Pure Swift and Foundation (NSDataDetector for phone
/// numbers and street addresses); nothing leaves the Mac.
public enum SecretDetectors {
    /// Every match in `text`, in reading order. Where two overlap, the more specific one wins
    /// (the order of `detectors`: a card number is not also a phone number).
    public static func detect(in text: String) -> [SecretMatch] {
        var kept: [SecretMatch] = []
        for detector in detectors {
            for match in detector(text) where !kept.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) {
                kept.append(match)
            }
        }
        return kept.sorted { $0.range.location < $1.range.location }
    }

    /// Most specific first.
    static let detectors: [@Sendable (String) -> [SecretMatch]] = [
        privateKeys, secretLinks, prefixedKeys, jsonWebTokens, ibans, cards, emails, ipAddresses, phones, addresses,
        highEntropyStrings,
    ]

    // MARK: Email

    static let emailPattern = #"(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}(?![A-Za-z0-9\-])"#

    public static func emails(_ text: String) -> [SecretMatch] {
        ranges(emailPattern, in: text).map { SecretMatch(kind: .email, range: $0) }
    }

    // MARK: Phone and address (NSDataDetector)

    static let phoneDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
    static let addressDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    /// Phone numbers with 7 to 15 digits (E.164 allows 15).
    public static func phones(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        return phoneDetector.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { result in
            let digits = ns.substring(with: result.range).filter(\.isASCIIDigit).count
            return (7...15).contains(digits) ? SecretMatch(kind: .phone, range: result.range) : nil
        }
    }

    public static func addresses(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        return addressDetector.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { SecretMatch(kind: .address, range: $0.range) }
    }

    // MARK: Payment cards

    /// 13 to 19 digits, single spaces or dashes allowed between them, passing the Luhn check.
    static let cardPattern = #"(?<![0-9\-])(?:[0-9][ \-]?){12,18}[0-9](?![0-9])"#

    public static func cards(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        return ranges(cardPattern, in: text).compactMap { range in
            let digits = ns.substring(with: range).filter(\.isASCIIDigit)
            return (13...19).contains(digits.count) && luhn(digits) ? SecretMatch(kind: .card, range: range) : nil
        }
    }

    /// The Luhn (mod 10) check of a string of digits.
    public static func luhn(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == digits.count, values.count > 1 else { return false }
        var sum = 0
        for (i, value) in values.reversed().enumerated() {
            if i % 2 == 1 {
                let doubled = value * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += value
            }
        }
        return sum % 10 == 0
    }

    // MARK: IBAN

    /// IBAN length per country (SWIFT IBAN registry).
    static let ibanLengths: [String: Int] = [
        "AD": 24, "AE": 23, "AL": 28, "AT": 20, "AZ": 28, "BA": 20, "BE": 16, "BG": 22, "BH": 22, "BR": 29, "BY": 28,
        "CH": 21, "CR": 22, "CY": 28, "CZ": 24, "DE": 22, "DK": 18, "DO": 28, "EE": 20, "EG": 29, "ES": 24, "FI": 18,
        "FO": 18, "FR": 27, "GB": 22, "GE": 22, "GI": 23, "GL": 18, "GR": 27, "GT": 28, "HR": 21, "HU": 28, "IE": 22,
        "IL": 23, "IQ": 23, "IS": 26, "IT": 27, "JO": 30, "KW": 30, "KZ": 20, "LB": 28, "LC": 32, "LI": 21, "LT": 20,
        "LU": 20, "LV": 21, "MC": 27, "MD": 24, "ME": 22, "MK": 19, "MR": 27, "MT": 31, "MU": 30, "NL": 18, "NO": 15,
        "PK": 24, "PL": 28, "PS": 29, "PT": 25, "QA": 29, "RO": 24, "RS": 22, "SA": 24, "SC": 31, "SE": 24, "SI": 19,
        "SK": 24, "SM": 27, "ST": 25, "SV": 28, "TL": 23, "TN": 24, "TR": 26, "UA": 29, "VA": 22, "VG": 24, "XK": 20,
    ]

    /// Country code, check digits, then exactly the country's length of letters and digits (single spaces
    /// allowed between them), passing the ISO 7064 mod-97 check.
    public static func ibans(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        let units = Array(text.utf16)
        func isAlnum(_ i: Int) -> Bool {
            guard i >= 0, i < units.count else { return false }
            let c = units[i]
            return (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c)
        }
        var found: [SecretMatch] = []
        for start in ranges(#"(?<![A-Za-z0-9])[A-Z]{2}[0-9]{2}"#, in: text).map(\.location) {
            guard let length = ibanLengths[ns.substring(with: NSRange(location: start, length: 2))] else { continue }
            var compact = "", i = start, end = start
            while compact.count < length, i < units.count {
                if isAlnum(i) {
                    compact.append(Character(UnicodeScalar(units[i])!))
                    i += 1
                    end = i
                } else if units[i] == 32, isAlnum(i + 1), !compact.isEmpty {
                    i += 1
                } else {
                    break
                }
            }
            guard compact.count == length, !isAlnum(end), ibanChecksum(compact) else { continue }
            found.append(SecretMatch(kind: .iban, range: NSRange(location: start, length: end - start)))
        }
        return found
    }

    /// ISO 13616: the first four characters moved to the end, letters as 10…35, the number mod 97 is 1.
    public static func ibanChecksum(_ iban: String) -> Bool {
        let compact = iban.uppercased().filter { !$0.isWhitespace }
        guard compact.count >= 5, compact.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        let rearranged = compact.dropFirst(4) + compact.prefix(4)
        var remainder = 0
        for character in rearranged {
            let value: Int
            if let digit = character.wholeNumberValue {
                value = digit
            } else if let ascii = character.asciiValue {
                value = Int(ascii) - 55   // A = 10
            } else {
                return false
            }
            remainder = (remainder * (value >= 10 ? 100 : 10) + value) % 97
        }
        return remainder == 1
    }

    // MARK: API keys and tokens

    /// Keys with a well-known prefix.
    static let keyPatterns = [
        #"sk-ant-[A-Za-z0-9_\-]{20,}"#,
        #"sk-[A-Za-z0-9_\-]{20,}"#,
        #"sk_(?:live|test)_[A-Za-z0-9]{16,}"#,
        #"gh[opusr]_[A-Za-z0-9]{30,}"#,
        #"github_pat_[A-Za-z0-9_]{30,}"#,
        #"AKIA[0-9A-Z]{16}"#,
        #"xox[bpas]-[A-Za-z0-9\-]{10,}"#,
        #"AIza[0-9A-Za-z_\-]{30,}"#,
        #"glpat-[A-Za-z0-9_\-]{20,}"#,
    ]

    public static func prefixedKeys(_ text: String) -> [SecretMatch] {
        var found: [SecretMatch] = []
        for pattern in keyPatterns {
            for range in ranges(#"(?<![A-Za-z0-9_\-])"# + pattern + #"(?![A-Za-z0-9])"#, in: text)
            where !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) {
                found.append(SecretMatch(kind: .apiKey, range: range))
            }
        }
        return found
    }

    /// Three base64url parts separated by dots, the first one a JSON object (the header).
    public static func jsonWebTokens(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        return ranges(#"(?<![A-Za-z0-9_\-.])[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}(?![A-Za-z0-9_\-.])"#, in: text)
            .compactMap { range in
                let header = ns.substring(with: range).split(separator: ".").first.map(String.init) ?? ""
                return isJSONObject(base64url: header) ? SecretMatch(kind: .apiKey, range: range) : nil
            }
    }

    static func isJSONObject(base64url part: String) -> Bool {
        var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return object is [String: Any]
    }

    /// A PEM private key header ("-----BEGIN RSA PRIVATE KEY-----", OpenSSH, EC, PGP…), with the base64
    /// lines under it and the END line when they are in the text.
    static let privateKeyPattern =
        #"-{3,}\s?BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?\s?-{3,}(?:\n[A-Za-z0-9+/=]{16,})*(?:\n-{3,}\s?END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?\s?-{3,})?"#

    public static func privateKeys(_ text: String) -> [SecretMatch] {
        ranges(privateKeyPattern, in: text).map { SecretMatch(kind: .privateKey, range: $0) }
    }

    /// Long random-looking strings: 20 or more characters without white space, Shannon entropy above
    /// 4 bits per character, letters and digits and at least three classes (lower, upper, digit, symbol).
    /// Hex digests and UUIDs stay below the threshold.
    public static let entropyThreshold = 4.0
    public static let entropyMinimumLength = 20

    public static func highEntropyStrings(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        return ranges(#"(?<![A-Za-z0-9+/=_\-])[A-Za-z0-9+/=_\-]{20,}(?![A-Za-z0-9+/=_\-])"#, in: text).compactMap { range in
            isHighEntropy(ns.substring(with: range)) ? SecretMatch(kind: .apiKey, range: range) : nil
        }
    }

    public static func isHighEntropy(_ token: String) -> Bool {
        guard token.count >= entropyMinimumLength else { return false }
        let lower = token.contains(where: \.isLowercase), upper = token.contains(where: \.isUppercase)
        let digit = token.contains(where: \.isASCIIDigit), symbol = token.contains { "+/=_-".contains($0) }
        guard digit, lower || upper, [lower, upper, digit, symbol].filter({ $0 }).count >= 3 else { return false }
        return shannonEntropy(token) > entropyThreshold
    }

    /// Bits per character.
    public static func shannonEntropy(_ text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for c in text { counts[c, default: 0] += 1 }
        let n = Double(text.count)
        return counts.values.reduce(0) { sum, count in
            let p = Double(count) / n
            return sum - p * log2(p)
        }
    }

    // MARK: IP addresses

    static let ipv4Pattern = #"(?<![0-9.])(?:(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(?!\.?[0-9])"#
    static let ipv6Pattern = #"(?<![0-9A-Za-z:.])[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}(?![0-9A-Za-z:])"#

    public static func ipAddresses(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        let v4 = ranges(ipv4Pattern, in: text).map { SecretMatch(kind: .ipAddress, range: $0) }
        let v6 = ranges(ipv6Pattern, in: text).compactMap { range in
            isIPv6(ns.substring(with: range)) ? SecretMatch(kind: .ipAddress, range: range) : nil
        }
        return v4 + v6
    }

    /// A valid IPv6 address (inet_pton) with at least three groups written out, so "::1" or a time
    /// such as 10:30:15 is not one.
    public static func isIPv6(_ text: String) -> Bool {
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return false }
        return text.split(separator: ":", omittingEmptySubsequences: true).count >= 3
    }

    // MARK: Links with secrets

    static let urlPattern = #"(?i)(?:\b[a-z][a-z0-9+.\-]*://|\bwww\.)[^\s<>"']+"#
    /// user:password@ in the authority: the credentials.
    static let userInfoPattern = #"^(?i)[a-z][a-z0-9+.\-]*://([^\s/@:]+:[^\s/@]+)@"#
    /// key=, token=, secret= (and names ending in them, password=, sig=) in the query: the value.
    static let secretQueryPattern = #"(?i)[?&;#][A-Za-z0-9_.\-]*(?:key|token|secret|password|passwd|pwd|sig|signature)=([^&\s#]{4,})"#

    public static func secretLinks(_ text: String) -> [SecretMatch] {
        let ns = text as NSString
        var found: [SecretMatch] = []
        for url in ranges(urlPattern, in: text) {
            let link = ns.substring(with: url)
            for pattern in [userInfoPattern, secretQueryPattern] {
                for inner in ranges(pattern, in: link, group: 1) {
                    found.append(SecretMatch(kind: .secretLink, range: NSRange(location: url.location + inner.location, length: inner.length)))
                }
            }
        }
        return found
    }

    // MARK: Helpers

    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression] = [:]
    private static let regexLock = NSLock()

    static func regex(_ pattern: String) -> NSRegularExpression {
        regexLock.lock()
        defer { regexLock.unlock() }
        if let cached = regexCache[pattern] { return cached }
        let compiled = try! NSRegularExpression(pattern: pattern)
        regexCache[pattern] = compiled
        return compiled
    }

    /// The ranges of `pattern` (or of its capture `group`) in `text`.
    static func ranges(_ pattern: String, in text: String, group: Int = 0) -> [NSRange] {
        let ns = text as NSString
        return regex(pattern).matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let range = match.range(at: group)
            return range.location == NSNotFound || range.length == 0 ? nil : range
        }
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
