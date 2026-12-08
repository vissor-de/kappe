// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What a redaction suggestion is. The titles and short labels follow Editor-redact-light.png
/// ("Email", "Street address" with the canvas label "Address", "Person name" with "Name").
public enum RedactionKind: String, Codable, CaseIterable, Sendable {
    case email, phone, address, card, iban, apiKey, privateKey, ipAddress, secretLink
    /// Found by the Apple Intelligence pass only (Phase 10).
    case personName
    /// Apple Intelligence: a date of birth, an ID number or another detail about a person.
    case personalDetail

    /// The inspector row's title.
    public var title: String {
        switch self {
        case .email: "Email"
        case .phone: "Phone number"
        case .address: "Street address"
        case .card: "Card number"
        case .iban: "IBAN"
        case .apiKey: "API key or token"
        case .privateKey: "Private key"
        case .ipAddress: "IP address"
        case .secretLink: "Link with a secret"
        case .personName: "Person name"
        case .personalDetail: "Personal detail"
        }
    }

    /// The label above the box on the canvas, and in "Email hidden".
    public var label: String {
        switch self {
        case .email: "Email"
        case .phone: "Phone"
        case .address: "Address"
        case .card: "Card"
        case .iban: "IBAN"
        case .apiKey: "Key"
        case .privateKey: "Private key"
        case .ipAddress: "IP"
        case .secretLink: "Link"
        case .personName: "Name"
        case .personalDetail: "Personal"
        }
    }

    /// For the banner: "an email", "2 emails".
    public func phrase(count: Int) -> String {
        let (one, many): (String, String) = switch self {
        case .email: ("an email", "emails")
        case .phone: ("a phone number", "phone numbers")
        case .address: ("a street address", "street addresses")
        case .card: ("a card number", "card numbers")
        case .iban: ("an IBAN", "IBANs")
        case .apiKey: ("an API key", "API keys")
        case .privateKey: ("a private key", "private keys")
        case .ipAddress: ("an IP address", "IP addresses")
        case .secretLink: ("a link with a secret", "links with secrets")
        case .personName: ("a name", "names")
        case .personalDetail: ("a personal detail", "personal details")
        }
        return count == 1 ? one : "\(count) \(many)"
    }

    /// "an email and a street address", "2 emails, an IBAN and an API key". Kinds in list order.
    public static func summary(_ counts: [(RedactionKind, Int)]) -> String {
        let parts = counts.filter { $0.1 > 0 }.map { $0.0.phrase(count: $0.1) }
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        default: return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        }
    }
}
