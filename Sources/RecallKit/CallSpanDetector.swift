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

    private struct Evidence {
        var platform: CallPlatform?
        var start: Date
        var end: Date
    }

    private struct Rival {
        var platform: CallPlatform
        var start: Date
        var seen: Date
        var speechSeconds: TimeInterval = 0
        var end: Date
    }

    private struct OpenCall {
        var span: CallSpan
        var seen: Date
        var heard: Date
        var held: TimeInterval = 0
        var rival: Rival?

        init(platform: CallPlatform, start: Date, seen: Date) {
            span = CallSpan(platform: platform, start: start, end: seen, speechSeconds: 0)
            self.seen = seen
            heard = seen
        }

        var lastCall: Date {
            max(seen, rival?.seen ?? seen)
        }

        func keeps(_ platform: CallPlatform, at time: Date, gap: TimeInterval) -> Bool {
            if time.timeIntervalSince(lastCall) <= gap {
                return true
            }
            return platform == span.platform && time.timeIntervalSince(heard) <= gap
        }

        func closed(before next: Date) -> CallSpan {
            var closed = span
            closed.end = min(closed.end, next)
            return closed
        }

        mutating func hear(from start: Date, to end: Date, gap: TimeInterval) {
            let seconds = end.timeIntervalSince(start)
            if start.timeIntervalSince(lastCall) <= gap {
                span.speechSeconds += seconds
                span.end = max(span.end, end)
                if var other = rival {
                    other.speechSeconds += seconds
                    other.end = max(other.end, end)
                    rival = other
                }
            } else if start.timeIntervalSince(heard) <= gap {
                held += seconds
            } else {
                return
            }
            heard = max(heard, end)
        }

        mutating func see(
            _ platform: CallPlatform,
            from start: Date,
            to end: Date,
            gap: TimeInterval
        ) -> OpenCall? {
            if platform == span.platform {
                span.speechSeconds += held
                held = 0
                span.end = max(span.end, heard, end)
                seen = max(seen, end)
                rival = nil
                return nil
            }
            var other = Rival(platform: platform, start: start, seen: end, end: end)
            if let current = rival, current.platform == platform {
                other = current
            }
            other.seen = max(other.seen, end)
            other.end = max(other.end, end)
            rival = other
            let lasted = other.seen.timeIntervalSince(other.start) >= gap
            let gone = start.timeIntervalSince(seen) > gap
            guard lasted || gone else { return nil }
            span.speechSeconds -= other.speechSeconds
            var next = OpenCall(platform: platform, start: other.start, seen: other.seen)
            next.span.end = other.end
            next.span.speechSeconds = other.speechSeconds
            next.heard = other.end
            return next
        }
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
        var open: OpenCall?
        for item in evidence {
            guard let platform = item.platform else {
                open?.hear(from: item.start, to: item.end, gap: gap)
                continue
            }
            guard var call = open, call.keeps(platform, at: item.start, gap: gap) else {
                if let call = open {
                    found.append(call.closed(before: item.start))
                }
                open = OpenCall(platform: platform, start: item.start, seen: item.end)
                continue
            }
            if let next = call.see(platform, from: item.start, to: item.end, gap: gap) {
                found.append(call.closed(before: next.span.start))
                open = next
            } else {
                open = call
            }
        }
        if let call = open {
            found.append(call.span)
        }
        return found.filter { $0.speechSeconds >= minimumSpeech }
    }
}
