import Foundation
import RecallCore
import RecallScreen
import RecallStorage

public struct OwnWindowView: Equatable, Sendable {
    public var windowID: UInt32
    public var title: String
    public var text: String
    public var moments: [Moment]
    public var transcripts: [TranscriptRecord]
    public var spans: [ClosedRange<Date>]

    public init(
        windowID: UInt32,
        title: String,
        text: String,
        moments: [Moment] = [],
        transcripts: [TranscriptRecord] = [],
        spans: [ClosedRange<Date>] = []
    ) {
        self.windowID = windowID
        self.title = title
        self.text = text
        self.moments = moments
        self.transcripts = transcripts
        self.spans = spans
    }
}

public struct OwnWindowReview: Sendable {
    static let mostFrames = 20_000
    private static let day: TimeInterval = 86_400

    static func copyLife(textDays: Int?) -> TimeInterval {
        min(7 * day, Double(textDays ?? 14) * day / 2)
    }

    static func oldestShown(textDays: Int?, now: Date) -> Date {
        guard let textDays else { return .distantPast }
        return now.addingTimeInterval(copyLife(textDays: textDays) - Double(textDays) * day)
    }

    static func oldestVideo(videoDays: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(videoDays) * day / 2)
    }

    struct Sources: Equatable {
        var moments: Set<UUID> = []
        var transcripts: Set<Int64> = []
        var frames: Set<Int64> = []

        func isMissing(from later: Sources) -> Bool {
            !moments.isSubset(of: later.moments) || !transcripts.isSubset(of: later.transcripts)
                || !frames.isSubset(of: later.frames)
        }
    }

    private let database: RecallDatabase
    private let mediaFiles: LazyMediaFiles
    let dataDirectory: URL
    private let hardware: HardwareTier

    public init(context: CaptureContext) {
        self.init(
            database: context.database,
            mediaFiles: context.mediaFiles,
            dataDirectory: context.dataDirectory,
            hardware: context.hardware
        )
    }

    init(
        database: RecallDatabase,
        mediaFiles: LazyMediaFiles,
        dataDirectory: URL,
        hardware: HardwareTier
    ) {
        self.database = database
        self.mediaFiles = mediaFiles
        self.dataDirectory = dataDirectory
        self.hardware = hardware
    }

    private struct Rules {
        var exclusions: ExclusionList
        var hidden: ShareFilter

        func allows(_ moment: Moment) -> Bool {
            guard !moment.bundleID.isEmpty, !OwnApp.isRecall(moment.bundleID),
                exclusions.exclusionReason(
                    bundleID: moment.bundleID,
                    windowTitle: moment.windowTitle,
                    url: moment.url
                ) == nil,
                !hidden.hides(
                    bundleID: moment.bundleID,
                    url: moment.url,
                    at: moment.timestamp,
                    through: max(moment.timestamp, moment.updatedAt ?? moment.timestamp)
                )
            else { return false }
            guard let url = moment.url else {
                return !BrowserURLReader.isBrowser(bundleID: moment.bundleID)
            }
            return hidden.hosts.isEmpty || URL(string: url)?.host()?.isEmpty == false
        }

        func allows(_ apps: VisibleApps, from start: Date, to end: Date) -> Bool {
            guard apps.browserWindows == 0 || hidden.hosts.isEmpty else { return false }
            return apps.bundleIDs.allSatisfy { app in
                !app.isEmpty && !OwnApp.isRecall(app)
                    && exclusions.exclusionReason(bundleID: app, windowTitle: "", url: nil) == nil
                    && !hidden.hides(bundleID: app, url: nil, at: start, through: end)
            }
        }
    }

    public func allows(_ view: OwnWindowView, now: Date = Date()) throws -> Bool {
        let config = try ConfigFile.load(dataDirectory: dataDirectory)
        let rules = Rules(exclusions: config.exclusions, hidden: config.claudeHidden)
        let policy = RetentionPolicy.resolve(config: config, hardware: hardware)
        let oldest = Self.oldestShown(textDays: policy.textDays, now: now)
        guard view.moments.allSatisfy({ $0.timestamp >= oldest }),
            view.transcripts.allSatisfy({ $0.startedAt >= oldest }),
            view.spans.allSatisfy({ $0.lowerBound >= oldest })
        else { return false }
        guard
            config.exclusions.exclusionReason(
                bundleID: OwnApp.bundleID,
                windowTitle: view.title,
                url: nil
            ) == nil
        else { return false }
        for shown in view.moments {
            guard rules.allows(shown), let rowID = try database.moments.rowID(for: shown.id),
                let stored = try database.moments.moments(rowIDs: [rowID])[rowID],
                rules.allows(stored)
            else { return false }
        }
        let ids = view.transcripts.compactMap(\.id)
        guard ids.count == view.transcripts.count else { return false }
        for start in stride(from: 0, to: ids.count, by: 500) {
            let wanted = Array(ids[start..<min(start + 500, ids.count)])
            let stored = try database.transcripts.segments(ids: wanted)
            guard wanted.allSatisfy({ stored[$0] != nil }) else { return false }
        }
        let oldestVideo = Self.oldestVideo(videoDays: policy.videoDays, now: now)
        return try view.spans.allSatisfy { try allows($0, rules: rules, oldestVideo: oldestVideo) }
    }

    func sources(of view: OwnWindowView) throws -> Sources {
        var found = Sources()
        for span in view.spans {
            let end = span.upperBound.addingTimeInterval(0.001)
            let moments = try database.moments.moments(
                from: span.lowerBound,
                to: end,
                withText: false
            )
            found.moments.formUnion(moments.map(\.id))
            let transcripts = try database.transcripts.segments(from: span.lowerBound, to: end)
            found.transcripts.formUnion(transcripts.compactMap(\.id))
            let frames = try database.video.frames(
                from: span.lowerBound,
                to: end,
                displayID: nil,
                limit: Self.mostFrames + 1
            )
            found.frames.formUnion(frames.compactMap(\.id))
        }
        return found
    }

    private func allows(_ span: ClosedRange<Date>, rules: Rules, oldestVideo: Date) throws -> Bool {
        let end = span.upperBound.addingTimeInterval(0.001)
        let moments = try database.moments.moments(
            from: span.lowerBound,
            to: end,
            withText: false
        )
        guard moments.allSatisfy(rules.allows) else { return false }
        let reader = CoverageReader(database: database, files: mediaFiles)
        guard try reader.localOnlyFrames(from: span.lowerBound, to: end).isEmpty else {
            return false
        }
        let frames = try database.video.frames(
            from: span.lowerBound,
            to: end,
            displayID: nil,
            limit: Self.mostFrames + 1
        )
        guard frames.count <= Self.mostFrames,
            frames.allSatisfy({ $0.capturedAt >= oldestVideo })
        else { return false }
        for (displayID, frames) in Dictionary(grouping: frames, by: \.displayID) {
            let answers = try reader.coverage(
                from: span.lowerBound.addingTimeInterval(-0.001),
                to: end,
                displayID: displayID
            )
            var index = 0
            for frame in frames.sorted(by: { $0.capturedAt < $1.capturedAt }) {
                let time = frame.capturedAt.addingTimeInterval(CoverageLimits.timeTolerance)
                while index < answers.count, answers[index].end <= time { index += 1 }
                guard index < answers.count, answers[index].start <= time,
                    case .kept(let evidence) = answers[index].answer,
                    !evidence.restriction.isLocalOnly, let apps = evidence.apps,
                    rules.allows(apps, from: answers[index].start, to: answers[index].end)
                else { return false }
            }
        }
        return true
    }
}
