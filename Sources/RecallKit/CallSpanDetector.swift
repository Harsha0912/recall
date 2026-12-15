import Foundation
import RecallCore
import RecallStorage

public enum CallPlatform: String, Sendable, Equatable, CaseIterable {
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

    private struct Evidence {
        var platform: CallPlatform?
        var start: Date
        var end: Date
    }

    public static func spans(
        moments: [Moment],
        transcripts: [TranscriptRecord],
        gap: TimeInterval = CallSpanDetector.defaultGap,
        minimumSpeech: TimeInterval = CallSpanDetector.defaultMinimumSpeech
    ) -> [CallSpan] {
        var evidence: [Evidence] = []
        for moment in moments {
            guard let platform = CallPlatform.of(moment) else { continue }
            let end = max(moment.updatedAt ?? moment.timestamp, moment.timestamp)
            evidence.append(Evidence(platform: platform, start: moment.timestamp, end: end))
        }
        guard !evidence.isEmpty else { return [] }
        for line in transcripts {
            let end = max(line.endedAt, line.startedAt)
            evidence.append(Evidence(platform: nil, start: line.startedAt, end: end))
        }
        evidence.sort { first, second in
            if first.start != second.start {
                return first.start < second.start
            }
            return first.platform != nil && second.platform == nil
        }

        var found: [CallSpan] = []
        var current: CallSpan?
        for item in evidence {
            let near = current.map { item.start.timeIntervalSince($0.end) <= gap } ?? false
            if let platform = item.platform {
                if near, var span = current, span.platform == platform {
                    span.end = max(span.end, item.end)
                    current = span
                } else {
                    if let span = current {
                        found.append(span)
                    }
                    current = CallSpan(
                        platform: platform,
                        start: item.start,
                        end: item.end,
                        speechSeconds: 0
                    )
                }
            } else if near, var span = current {
                span.end = max(span.end, item.end)
                span.speechSeconds += item.end.timeIntervalSince(item.start)
                current = span
            }
        }
        if let span = current {
            found.append(span)
        }
        return found.filter { $0.speechSeconds >= minimumSpeech }
    }
}
