import Foundation
import IOKit.ps

public struct BatteryCheck: Sendable {
    public static let threshold = 0.3

    private let isLow: @Sendable () -> Bool

    public init(isLow: @escaping @Sendable () -> Bool) {
        self.isLow = isLow
    }

    public var shouldWait: Bool { isLow() }

    public static let live = below(threshold)

    public static func below(_ fraction: Double) -> BatteryCheck {
        BatteryCheck {
            guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
                type == kIOPSBatteryPowerValue
            else {
                return false
            }
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
            for source in sources {
                guard
                    let description = IOPSGetPowerSourceDescription(info, source)?
                        .takeUnretainedValue() as? [String: Any],
                    let current = description[kIOPSCurrentCapacityKey] as? Double,
                    let maximum = description[kIOPSMaxCapacityKey] as? Double, maximum > 0
                else { continue }
                return current / maximum < fraction
            }
            return false
        }
    }

    public static let never = BatteryCheck { false }

    public static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        else { return false }
        return type == kIOPSBatteryPowerValue
    }
}
