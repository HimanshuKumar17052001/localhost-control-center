import Foundation
import IOKit.ps

/// Polling intervals that slow down while the panel is closed and slow down
/// further on battery, so the app costs close to nothing while idle.
enum Power {
    /// True when the Mac runs on battery power.
    static var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    /// `expanded` while the panel is open; `collapsed` when closed on AC power;
    /// `battery` when closed on battery.
    static func interval(expanded: Bool, open: TimeInterval, closed: TimeInterval, battery: TimeInterval) -> TimeInterval {
        if expanded { return open }
        return isOnBattery ? battery : closed
    }
}
