import Foundation
import IOKit.ps

/// Answers "should background work wait to save battery?".
///
/// Embedding is the heaviest thing Recall does after transcription, and none
/// of it is urgent: the rows wait in the database. So the indexer waits while
/// the Mac runs on battery below `threshold`, and catches up on power.
public struct BatteryCheck: Sendable {
    public static let threshold = 0.3

    private let isLow: @Sendable () -> Bool

    /// Tests pass a fixed answer.
    public init(isLow: @escaping @Sendable () -> Bool) {
        self.isLow = isLow
    }

    public var shouldWait: Bool { isLow() }

    /// The real check, through IOKit's power source API. It reads a value
    /// macOS already keeps, so calling it every round costs nothing.
    public static let live = BatteryCheck {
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
            return current / maximum < threshold
        }
        return false
    }

    /// Never waits. For `recall index run`, which a person started on purpose.
    public static let never = BatteryCheck { false }
}
