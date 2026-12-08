// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One plain sentence for a failure the user sees (Phase 13: error states). The common cases get Kappe's
/// own wording; anything else falls back to the system's short description.
public enum PlainError {
    public enum Kind: Equatable, Sendable {
        case diskFull
        case fileMissing
        case noPermission
        case readOnly
        case trashUnavailable
        case other
    }

    public static func kind(of error: Error) -> Kind {
        var ns = error as NSError
        // Look through to the file system error underneath (CocoaError wrapping POSIX, and the reverse).
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, ns.domain != NSCocoaErrorDomain { ns = underlying }
        switch (ns.domain, ns.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)), (NSPOSIXErrorDomain, Int(EDQUOT)):
            return .diskFull
        case (NSCocoaErrorDomain, NSFileNoSuchFileError), (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
             (NSPOSIXErrorDomain, Int(ENOENT)):
            return .fileMissing
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSCocoaErrorDomain, NSFileWriteNoPermissionError),
             (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
            return .noPermission
        case (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError), (NSPOSIXErrorDomain, Int(EROFS)):
            return .readOnly
        case (NSCocoaErrorDomain, NSFeatureUnsupportedError):
            return .trashUnavailable
        default:
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== ns {
                let inner = kind(of: underlying)
                if inner != .other { return inner }
            }
            return .other
        }
    }

    /// "The disk is full." and the like; at most 60 characters.
    public static func message(for error: Error) -> String {
        switch kind(of: error) {
        case .diskFull: return "The disk is full."
        case .fileMissing: return "The file is missing. It may have been moved or deleted."
        case .noPermission: return "Kappe isn’t allowed to use this folder."
        case .readOnly: return "The disk is read-only."
        case .trashUnavailable: return "This disk has no Trash."
        case .other:
            let ns = error as NSError
            let text = ns.localizedFailureReason ?? ns.localizedDescription
            return text.count > 60 ? String(text.prefix(59)) + "…" : text
        }
    }
}
