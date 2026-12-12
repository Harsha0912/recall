import Foundation
import RecallCore

public struct DigestSchedule: Sendable {
    public static let catchUpDays = 3
    public static let maximumAttempts = 2

    public var hour: Int
    public var calendar: Calendar

    public init(hour: Int, calendar: Calendar = .current) {
        self.hour = hour
        self.calendar = calendar
    }

    public func startOfWindow(on now: Date) -> Date? {
        calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now)
    }

    public func dueDays(now: Date, written: Set<String>, state: DigestState) -> [String] {
        guard let opens = startOfWindow(on: now), now >= opens else { return [] }
        let today = calendar.startOfDay(for: now)
        return (1...Self.catchUpDays).compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else {
                return nil
            }
            let day = DigestDay.name(of: date, in: calendar)
            let done = written.contains(day) && !state.writtenEarly.contains(day)
            guard !done, state.skipped[day] == nil,
                state.attempts[day, default: 0] < Self.maximumAttempts
            else { return nil }
            return day
        }
    }

    public func oldestKeptDay(now: Date) -> String {
        let today = calendar.startOfDay(for: now)
        let oldest = calendar.date(byAdding: .day, value: -DigestState.keptDays, to: today)
        return DigestDay.name(of: oldest ?? today, in: calendar)
    }
}

public enum DigestDecision: Equatable, Sendable {
    case off(String)
    case wait(String)
    case download
    case run
}

public enum DigestPolicy {
    public static let batteryThreshold = 0.5

    public static let lightTierReason =
        "off: the digest needs a Mac with 16 GB of memory or more (the heavy tier)"

    public static let disabledReason =
        "off. Turn it on with \"digest\": {\"enabled\": true} in config.json"

    public static func decide(
        settings: DigestSettings,
        tier: HardwareTier,
        callMode: Bool,
        batteryLow: Bool,
        busy: Bool,
        modelReady: Bool,
        workerFound: Bool
    ) -> DigestDecision {
        guard tier == .heavy else { return .off(lightTierReason) }
        guard settings.isEnabled else { return .off(disabledReason) }
        guard workerFound else { return .off(DigestFailure.workerMissing.description) }
        guard !callMode else { return .wait("waiting: call mode is on") }
        guard modelReady else { return .download }
        guard !batteryLow else { return .wait("waiting: the battery is below half") }
        guard !busy else { return .wait("waiting: Recall is busy with upkeep") }
        return .run
    }
}
