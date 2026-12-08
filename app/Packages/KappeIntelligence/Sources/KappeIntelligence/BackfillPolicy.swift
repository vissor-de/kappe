// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import IOKit.ps

/// The Mac's power at one moment.
public struct PowerState: Sendable, Equatable {
    /// On the power adapter (or a desktop Mac without a battery).
    public var onPower: Bool
    /// 0...1; nil when there is no battery.
    public var batteryLevel: Double?

    public init(onPower: Bool, batteryLevel: Double?) {
        self.onPower = onPower
        self.batteryLevel = batteryLevel
    }

    /// Read from IOKit's power sources.
    public static func current() -> PowerState {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return PowerState(onPower: true, batteryLevel: nil) }
        let onPower = (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) != kIOPSBatteryPowerValue
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerState(onPower: onPower, batteryLevel: nil)
        }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return PowerState(onPower: onPower, batteryLevel: Double(current) / Double(max))
        }
        return PowerState(onPower: onPower, batteryLevel: nil)
    }
}

/// When the background backfill may run: on power or above 30 % battery, and not while a capture
/// overlay is open. Naming a capture just taken is not held back by this.
public enum BackfillPolicy {
    public static let minimumBattery = 0.30

    public static func allows(power: PowerState, overlayOpen: Bool) -> Bool {
        guard !overlayOpen else { return false }
        if power.onPower { return true }
        guard let level = power.batteryLevel else { return true }
        return level > minimumBattery
    }
}
