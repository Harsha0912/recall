import Foundation

public enum AppHideDuration: CaseIterable, Equatable, Sendable {
    case fifteenMinutes, oneHour, untilTomorrow, always

    func end(from now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .fifteenMinutes: now.addingTimeInterval(900)
        case .oneHour: now.addingTimeInterval(3600)
        case .untilTomorrow: calendar.dateInterval(of: .day, for: now)?.end
        case .always: nil
        }
    }
}

public struct AppHideInterval: Equatable, Codable, Sendable {
    public let bundleID: String
    public let start: Date
    public let end: Date

    public init(bundleID: String, start: Date, end: Date) {
        self.bundleID = bundleID
        self.start = start
        self.end = end
    }
}

public struct ActiveAppHide: Equatable, Sendable {
    public let bundleID: String
    public let until: Date?
}

extension ShareFilter {
    public func activeAppHides(now: Date = Date()) -> [ActiveAppHide] {
        var active: [String: ActiveAppHide] = [:]
        for span in intervals where span.start <= now && now < span.end {
            let key = span.bundleID.lowercased()
            if let end = active[key]?.until, end >= span.end { continue }
            active[key] = ActiveAppHide(bundleID: span.bundleID, until: span.end)
        }
        for id in bundleIDs {
            active[id.lowercased()] = ActiveAppHide(bundleID: id, until: nil)
        }
        return active.values.sorted { $0.bundleID.lowercased() < $1.bundleID.lowercased() }
    }

    package mutating func setAppHide(
        _ bundleID: String,
        duration: AppHideDuration?,
        now: Date,
        calendar: Calendar
    ) {
        let key = bundleID.lowercased()
        if duration == .always && bundleIDs.contains(where: { $0.lowercased() == key }) { return }
        bundleIDs.removeAll { $0.lowercased() == key }
        let replaced = intervals.filter { span in
            span.bundleID.lowercased() == key && span.start <= now && span.end >= now
        }
        intervals.removeAll(where: replaced.contains)
        let end = duration?.end(from: now, calendar: calendar)
        if duration != nil && end == nil {
            bundleIDs.append(bundleID)
        }
        let starts = Set(replaced.map(\.start) + [now])
        for start in starts.sorted() where start < (end ?? now) {
            intervals.append(AppHideInterval(bundleID: bundleID, start: start, end: end ?? now))
        }
    }

    package mutating func extendAppHides(from old: Date, to new: Date, unseen: TimeInterval) {
        let gap = max(0, unseen)
        let start = new.addingTimeInterval(-gap)
        let running = intervals.filter {
            $0.start <= old && old.addingTimeInterval(-gap) < $0.end && start < $0.start
        }
        for span in running {
            let key = span.bundleID.lowercased()
            let end = min(span.end, new.addingTimeInterval(span.end.timeIntervalSince(old)))
            let isCovered = intervals.contains {
                $0.bundleID.lowercased() == key && $0.start <= start && $0.end >= end
            }
            guard !isCovered else { continue }
            intervals.append(AppHideInterval(bundleID: span.bundleID, start: start, end: end))
        }
    }
}
