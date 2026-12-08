// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public extension Error {
    /// For logs: the error's domain and code only ("NSCocoaErrorDomain 260", "KappeEditor.EditStorage.StorageError 2"),
    /// plus those of the underlying error. Never the message or associated values: they can hold paths,
    /// file names or recognised text. Log it with `privacy: .public`; anything else about an error stays private.
    var logSummary: String {
        let ns = self as NSError
        var summary = "\(ns.domain) \(ns.code)"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            summary += " (\(underlying.domain) \(underlying.code))"
        }
        return summary
    }
}
