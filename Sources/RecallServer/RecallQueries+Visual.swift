import CoreGraphics
import CryptoKit
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

package enum VisualWithheld: Error, Equatable, Sendable {
    case notApproved
    case approvalMismatch
    case revoked
    case deleted
    case sourceMissing
    case sourceAmbiguous
    case unprovenApp
    case protected
    case hidden
    case away
    case otherDisplay
    case stale
    case future
    case visualRecordOff
    case tooLarge
    case unreadable
    case settingsUnreadable
}

package struct VisualStill: Equatable, Sendable {
    package let frameID: Int64
    package let capturedAt: Date
    package let displayID: UInt32
    package let appName: String
    package let image: Data
    package let mimeType: String
    package let width: Int
    package let height: Int
    package let sha256: String
}

enum VisualAsk: Equatable, Sendable {
    case instant(Date)
    case interval(since: Date, until: Date)
}

struct VisualSpeech: Equatable, Sendable {
    let startedAt: Date
    let endedAt: Date
    let speaker: String?
}

struct SharedStill: Equatable, Sendable {
    let still: VisualStill
    let offsetMilliseconds: Int
    let speech: VisualSpeech?
}

struct VisualShare: Equatable, Sendable {
    let stills: [SharedStill]
    let hasMore: Bool
}

struct VisualPolicy: Sendable {
    let exclusions: ExclusionList
    let hidden: ShareFilter
    let visualRecordOff: Bool

    init(config: RecallConfig) {
        var protected = config.exclusions
        protected.recordsPrivateWindows = false
        exclusions = protected
        hidden = config.claudeHidden
        visualRecordOff = config.visualRecord.enabled == false
    }
}

struct VisualSource: Equatable, Sendable {
    let frame: FrameRecord
    let segment: VideoSegment
    let momentID: UUID
    let appName: String
}

struct VisualEvidence: Sendable {
    let raw: RecallDatabase
    let shared: RecallDatabase
    let policy: VisualPolicy

    func source(frameID: Int64, through asked: Date?, now: Date) throws -> VisualSource {
        if policy.visualRecordOff { throw VisualWithheld.visualRecordOff }
        guard let frame = try raw.video.frame(id: frameID) else { throw VisualWithheld.deleted }
        guard try shared.video.frame(id: frameID) == frame else { throw VisualWithheld.hidden }
        let captured = frame.capturedAt
        let through = asked ?? captured
        guard through <= now else { throw VisualWithheld.future }
        guard let segment = try raw.video.segment(id: frame.videoSegmentID) else {
            throw VisualWithheld.deleted
        }
        guard through >= captured, through < segment.endedAt,
            through.timeIntervalSince(captured) <= RecallQueries.visualStaleLimit
        else { throw VisualWithheld.stale }
        do {
            try ExactFrameImage.validate(frame, segment: segment, database: raw)
        } catch {
            throw VisualWithheld.sourceAmbiguous
        }
        guard segment.bytes > 0, segment.bytes <= RecallQueries.visualSegmentByteLimit else {
            throw VisualWithheld.tooLarge
        }
        let quiet = RecallQueries.visualOtherDisplayQuiet
        let recorded = try raw.video.segments(from: captured - quiet, to: through + quiet)
        guard recorded.allSatisfy({ $0.displayID == frame.displayID }) else {
            throw VisualWithheld.otherDisplay
        }
        let allowance = PendingMediaRows.momentLinkAllowance
        let frames = try raw.video.frames(from: captured - allowance, to: through + allowance)
        guard frames.allSatisfy({ $0.displayID == frame.displayID }) else {
            throw VisualWithheld.otherDisplay
        }
        guard frames.filter({ $0.capturedAt == captured }).count == 1 else {
            throw VisualWithheld.sourceAmbiguous
        }
        guard !frames.contains(where: { $0.capturedAt > captured && $0.capturedAt <= through })
        else { throw VisualWithheld.stale }
        guard
            try raw.moments.awayStretches(from: captured - allowance, to: through + allowance)
                .isEmpty
        else { throw VisualWithheld.away }
        guard let rowID = frame.momentRowID,
            let linked = try raw.moments.moments(rowIDs: [rowID])[rowID]
        else { throw VisualWithheld.sourceMissing }
        func seenUntil(_ moment: Moment) -> Date {
            max(moment.timestamp, moment.updatedAt ?? .distantPast)
        }
        let nearby = try raw.moments.moments(
            from: captured - MomentStore.onScreenLimit,
            to: through.addingTimeInterval(allowance + 0.001),
            withText: false
        )
        guard
            let inEffect = nearby.filter({ $0.timestamp <= through })
                .max(by: { $0.timestamp < $1.timestamp }),
            seenUntil(inEffect).addingTimeInterval(allowance) >= through
        else { throw VisualWithheld.unprovenApp }
        let window = nearby.filter {
            $0.timestamp <= through + allowance && seenUntil($0) >= captured - allowance
        }
        for moment in window + [linked] {
            if policy.exclusions.exclusionReason(
                bundleID: moment.bundleID,
                windowTitle: moment.windowTitle,
                url: moment.url
            ) != nil {
                throw VisualWithheld.protected
            }
            if policy.hidden.hides(
                bundleID: moment.bundleID,
                url: moment.url,
                at: min(moment.timestamp, captured),
                through: max(seenUntil(moment), through)
            ) {
                throw VisualWithheld.hidden
            }
        }
        guard window.contains(where: { $0.id == linked.id }) else {
            throw VisualWithheld.sourceAmbiguous
        }
        guard !inEffect.bundleID.isEmpty,
            window.allSatisfy({ $0.bundleID.lowercased() == inEffect.bundleID.lowercased() }),
            window.contains(where: { $0.timestamp <= captured }),
            window.contains(where: { seenUntil($0) >= captured })
        else { throw VisualWithheld.unprovenApp }
        return VisualSource(
            frame: frame,
            segment: segment,
            momentID: inEffect.id,
            appName: inEffect.appName
        )
    }
}

extension RecallQueries {
    static let visualStaleLimit: TimeInterval = 5
    static let visualTimeGrain: TimeInterval = 0.001
    static let visualOtherDisplayQuiet: TimeInterval = 3_600
    static let visualSegmentByteLimit = 268_435_456
    static let visualStillLimit = 3
    static let visualLongestInterval: TimeInterval = 60

    func visualEvidence() throws -> VisualEvidence {
        do {
            let current = try refreshingClaudeFilter()
            let config = try ConfigFile.load(dataDirectory: dataDirectory)
            return VisualEvidence(
                raw: database.hiding(ShareFilter()),
                shared: current.database,
                policy: VisualPolicy(config: config)
            )
        } catch {
            throw VisualWithheld.settingsUnreadable
        }
    }

    func visualRender(_ source: VisualSource, movies: inout [String: VisualMovie]) async throws
        -> VisualStill
    {
        guard let mediaFiles, let frameID = source.frame.id else { throw VisualWithheld.unreadable }
        let image: CGImage
        do {
            let file = source.segment.file
            let movie = try movies[file] ?? VisualMovie(data: mediaFiles.store().read(file))
            movies[file] = movie
            image = try await movie.image(
                milliseconds: source.frame.offsetMilliseconds,
                elapsed: source.frame.capturedAt.timeIntervalSince(source.segment.startedAt)
            )
        } catch {
            throw VisualWithheld.unreadable
        }
        guard let encoded = VisualJPEG.encode(image) else { throw VisualWithheld.tooLarge }
        return VisualStill(
            frameID: frameID,
            capturedAt: source.frame.capturedAt,
            displayID: source.frame.displayID,
            appName: source.appName,
            image: encoded.data,
            mimeType: VisualJPEG.mimeType,
            width: encoded.width,
            height: encoded.height,
            sha256: SHA256.hash(data: encoded.data).map { String(format: "%02x", $0) }.joined()
        )
    }

    package func visualPreview(
        frameID: Int64,
        now: @Sendable () -> Date = { Date() }
    ) async -> Result<VisualStill, VisualWithheld> {
        do {
            let source = try visualEvidence().source(frameID: frameID, through: nil, now: now())
            var movies: [String: VisualMovie] = [:]
            let still = try await visualRender(source, movies: &movies)
            guard try visualEvidence().source(frameID: frameID, through: nil, now: now()) == source
            else { return .failure(.sourceAmbiguous) }
            return .success(still)
        } catch let reason as VisualWithheld {
            return .failure(reason)
        } catch {
            return .failure(.unreadable)
        }
    }

    func visualStills(_ ask: VisualAsk, display: UInt32?, sharing: VisualSharing) async
        -> Result<VisualShare, VisualWithheld>
    {
        do {
            return .success(try await redeemedStills(ask, display: display, sharing: sharing))
        } catch let reason as VisualWithheld {
            return .failure(reason)
        } catch {
            return .failure(.unreadable)
        }
    }

    private func redeemedStills(_ ask: VisualAsk, display: UInt32?, sharing: VisualSharing)
        async throws -> VisualShare
    {
        let start: Date
        let end: Date
        let instant: Date?
        switch ask {
        case .instant(let at):
            (start, end, instant) = (at - Self.visualStaleLimit, at + Self.visualTimeGrain, at)
        case .interval(let since, let until):
            (start, end, instant) = (since, until, nil)
        }
        guard (instant ?? end) <= sharing.now() else { throw VisualWithheld.future }
        let store = VisualApproval.store(of: dataDirectory)
        func open() throws -> [VisualApproval] {
            let recipient = VisualRecipient.current(
                registration: sharing.registration,
                in: dataDirectory
            )
            guard let recipient else { return [] }
            let time = sharing.now()
            return try sharing.approvals.open(for: recipient, from: start, through: end)
                .filter { approval in
                    let captured = approval.capturedAt
                    return approval.allows(recipient, store: store, at: time)
                        && captured >= start && (instant == nil ? captured < end : captured <= end)
                        && (display == nil || approval.displayID == display)
                }
        }
        var byFrame: [Int64: VisualApproval] = [:]
        for approval in try open().sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            byFrame[approval.frameID] = byFrame[approval.frameID] ?? approval
        }
        let ordered = byFrame.values.sorted {
            ($0.capturedAt, $0.frameID) < ($1.capturedAt, $1.frameID)
        }
        guard !ordered.isEmpty else { throw VisualWithheld.notApproved }
        guard Set(ordered.map(\.displayID)).count == 1 else { throw VisualWithheld.otherDisplay }
        let chosen =
            instant == nil ? Array(ordered.prefix(Self.visualStillLimit)) : Array(ordered.suffix(1))
        func through(_ approval: VisualApproval) -> Date? {
            instant.map { max($0, approval.capturedAt) }
        }

        let before = try visualEvidence()
        var movies: [String: VisualMovie] = [:]
        var rendered: [(approval: VisualApproval, source: VisualSource, still: VisualStill)] = []
        var firstReason: VisualWithheld?
        for approval in chosen {
            do {
                let source = try before.source(
                    frameID: approval.frameID,
                    through: through(approval),
                    now: sharing.now()
                )
                let still = try await visualRender(source, movies: &movies)
                guard
                    abs(still.capturedAt.timeIntervalSince(approval.capturedAt))
                        < Self.visualTimeGrain,
                    still.displayID == approval.displayID, still.sha256 == approval.sha256
                else { throw VisualWithheld.approvalMismatch }
                rendered.append((approval, source, still))
            } catch let reason as VisualWithheld {
                firstReason = firstReason ?? reason
            }
        }
        movies = [:]

        let after = try visualEvidence()
        let stillOpen = try open()
        let proven = rendered.filter { item in
            let current = try? after.source(
                frameID: item.approval.frameID,
                through: through(item.approval),
                now: sharing.now()
            )
            return current == item.source && stillOpen.contains(item.approval)
        }
        let speech = try proven.map { try visualSpeech(at: $0.still.capturedAt) }
        guard try sharing.approvals.redeem(chosen.filter(stillOpen.contains), at: sharing.now())
        else { throw VisualWithheld.revoked }
        guard !proven.isEmpty else { throw firstReason ?? VisualWithheld.revoked }
        return VisualShare(
            stills: zip(proven, speech).map { item, speech in
                let offset = Int(
                    (item.still.capturedAt.timeIntervalSince(instant ?? start) * 1000).rounded()
                )
                return SharedStill(
                    still: item.still,
                    offsetMilliseconds: instant == nil ? offset : min(0, offset),
                    speech: speech
                )
            },
            hasMore: instant == nil && ordered.count > chosen.count
        )
    }

    private func visualSpeech(at time: Date) throws -> VisualSpeech? {
        try database.transcripts.segments(
            from: time,
            to: time.addingTimeInterval(Self.visualTimeGrain),
            limit: 1,
            withTextOnly: true
        ).first.map {
            VisualSpeech(startedAt: $0.startedAt, endedAt: $0.endedAt, speaker: $0.speaker)
        }
    }
}
