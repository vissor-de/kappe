// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import OSLog

/// Apple Intelligence availability for the whole app (Settings reads it). Checked at launch, when Kappe
/// becomes active, and every minute until the model is available (it may still be downloading).
@MainActor
@Observable
public final class IntelligenceService {
    public static let shared = IntelligenceService()

    public private(set) var availability: IntelligenceAvailability
    @ObservationIgnored private let check: @Sendable () -> IntelligenceAvailability
    @ObservationIgnored private var observers: [@MainActor (IntelligenceAvailability) -> Void] = []
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "pro.kappe.Kappe", category: "intelligence")

    public init(check: @escaping @Sendable () -> IntelligenceAvailability = { IntelligenceAvailability.current() }) {
        self.check = check
        availability = check()
    }

    public var isAvailable: Bool { availability.isAvailable }

    /// Called with every change.
    public func onChange(_ observer: @escaping @MainActor (IntelligenceAvailability) -> Void) {
        observers.append(observer)
    }

    /// Reads the availability again; tells observers when it changed.
    public func refresh() {
        let now = check()
        if now != availability {
            log.notice("Apple Intelligence: \(now.logName, privacy: .public) (was \(self.availability.logName, privacy: .public))")
            availability = now
            observers.forEach { $0(now) }
        }
        schedulePoll()
    }

    /// Starts the checks; logs the state once.
    public func start() {
        log.notice("Apple Intelligence: \(self.availability.logName, privacy: .public)")
        schedulePoll()
    }

    private func schedulePoll() {
        poll?.cancel()
        poll = nil
        // Nothing to wait for on an old macOS or an ineligible Mac.
        guard availability == .modelNotReady || availability == .notEnabled else { return }
        poll = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
