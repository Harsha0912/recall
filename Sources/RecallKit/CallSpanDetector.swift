import Foundation
import RecallCore
import RecallStorage

public enum CallPlatform: String, Sendable, Equatable {
    case zoom
    case teams
    case faceTime
    case meet

    private static let apps: [String: CallPlatform] = [
        "us.zoom.xos": .zoom,
        "com.microsoft.teams": .teams,
        "com.microsoft.teams2": .teams,
        "com.apple.FaceTime": .faceTime,
    ]

    static func of(_ moment: Moment) -> CallPlatform? {
        if let platform = apps[moment.bundleID] {
            return platform
        }
        guard let link = moment.url, let parts = URLComponents(string: link),
            let host = parts.host?.lowercased()
        else { return nil }
        let path = parts.path.lowercased()
        if host == "meet.google.com", path.count > 1, path.contains("-") {
            return .meet
        }
        let zoomHost = host == "zoom.us" || host.hasSuffix(".zoom.us")
        if zoomHost, path.hasPrefix("/j/") || path.hasPrefix("/wc/") {
            return .zoom
        }
        if host == "teams.microsoft.com" || host == "teams.live.com" {
            return .teams
        }
        return nil
    }
}

public struct CallSpan: Sendable, Equatable {
    public var platform: CallPlatform
    public var start: Date
    public var end: Date
    public var speechSeconds: TimeInterval

    public var duration: TimeInterval {
        end.timeIntervalSince(start)
    }

    public init(platform: CallPlatform, start: Date, end: Date, speechSeconds: TimeInterval) {
        self.platform = platform
        self.start = start
        self.end = end
        self.speechSeconds = speechSeconds
    }
}

public enum CallSpanDetector {
    public static let defaultGap: TimeInterval = 300
    public static let defaultMinimumSpeech: TimeInterval = 30

    public static func spans(
        moments: [Moment],
        transcripts: [TranscriptRecord],
        gap: TimeInterval = CallSpanDetector.defaultGap,
        minimumSpeech: TimeInterval = CallSpanDetector.defaultMinimumSpeech
    ) -> [CallSpan] {
        var sightings: [CallSpan] = []
        for moment in moments {
            guard let platform = CallPlatform.of(moment) else { continue }
            let end = max(moment.updatedAt ?? moment.timestamp, moment.timestamp)
            sightings.append(
                CallSpan(platform: platform, start: moment.timestamp, end: end, speechSeconds: 0)
            )
        }
        sightings.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        var lines = transcripts.map {
            DateInterval(start: $0.startedAt, end: max($0.startedAt, $0.endedAt))
        }
        lines.sort()

        func talking(from start: Date, to end: Date) -> Bool {
            var heard = start
            for line in lines where line.end >= start {
                if line.start > end {
                    break
                }
                if line.start.timeIntervalSince(heard) > gap {
                    return false
                }
                heard = max(heard, line.end)
            }
            return end.timeIntervalSince(heard) <= gap
        }

        func add(_ run: CallSpan, to runs: inout [CallSpan]) {
            guard let last = runs.last, last.platform == run.platform,
                talking(from: last.end, to: run.start)
            else {
                runs.append(run)
                return
            }
            runs[runs.count - 1].end = max(last.end, run.end)
        }

        func isGlance(_ run: CallSpan, after last: CallSpan?) -> Bool {
            guard let last, last.platform != run.platform else { return false }
            return run.duration < gap && run.start.timeIntervalSince(last.end) <= gap
        }

        var runs: [CallSpan] = []
        for sighting in sightings {
            add(sighting, to: &runs)
        }
        var kept: [CallSpan] = []
        for run in runs where !isGlance(run, after: kept.last) {
            add(run, to: &kept)
        }

        var found = kept
        for line in lines {
            guard let index = kept.lastIndex(where: { $0.start <= line.start }),
                line.start.timeIntervalSince(kept[index].end) <= gap
            else { continue }
            found[index].end = max(found[index].end, line.end)
            found[index].speechSeconds += line.duration
        }
        for index in found.indices.dropLast() {
            found[index].end = min(found[index].end, found[index + 1].start)
        }
        return found.filter { $0.speechSeconds >= minimumSpeech }
    }
}
