// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Whether Apple Intelligence can run on this Mac now. Nothing runs unless `.available`.
public enum IntelligenceAvailability: Sendable, Equatable {
    case available
    /// Apple Intelligence is on, but the model is still downloading or preparing.
    case modelNotReady
    /// Apple Intelligence is turned off in System Settings.
    case notEnabled
    /// This Mac cannot run Apple Intelligence.
    case deviceNotEligible
    /// macOS older than 27.
    case osTooOld

    public var isAvailable: Bool { self == .available }

    /// Asks FoundationModels (macOS 27 and later; the framework is weak-linked).
    public static func current() -> IntelligenceAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.appleIntelligenceNotEnabled): return .notEnabled
            case .unavailable(.deviceNotEligible): return .deviceNotEligible
            case .unavailable(.modelNotReady): return .modelNotReady
            case .unavailable: return .modelNotReady
            }
        }
        #endif
        return .osTooOld
    }

    /// For logs.
    public var logName: String {
        switch self {
        case .available: "available"
        case .modelNotReady: "model not ready"
        case .notEnabled: "not enabled"
        case .deviceNotEligible: "device not eligible"
        case .osTooOld: "macOS too old"
        }
    }
}
