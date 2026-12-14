import Foundation
import RecallCore
import RecallStorage

actor RetainedSearch {
    struct Peer: Equatable, Sendable {
        let account: UUID
        let client: UUID
    }

    enum Source: Equatable, Sendable {
        case screen
        case speech(AudioStream)
    }

    struct Scope: Equatable, Sendable {
        let peer: Peer
        let source: Source
        let bundle: String
        let since: Date
        let until: Date
    }

    enum Evidence: Equatable, Sendable {
        case screen(Moment)
        case speech(TranscriptRecord)
    }

    struct Origin: Sendable {
        let nativeEvidence: Evidence
        let bundle: String
        let title: String
        let url: String?
        let isPrivate: Bool
    }

    struct Excerpt: Equatable, Sendable {
        let startedAt: Date
        let snippet: String
    }

    final class Review: Sendable {
        let scope: Scope
        fileprivate let expires: ContinuousClock.Instant

        fileprivate init(_ scope: Scope, expires: ContinuousClock.Instant) {
            self.scope = scope
            self.expires = expires
        }
    }

    final class Approval: Sendable {
        let scope: Scope
        private let expires: ContinuousClock.Instant
        private let now: @Sendable () -> ContinuousClock.Instant

        fileprivate init(_ scope: Scope, now: @escaping @Sendable () -> ContinuousClock.Instant) {
            self.scope = scope
            self.now = now
            expires = now() + .seconds(300)
        }

        var isFresh: Bool { now() < expires }
    }

    private let database: RecallDatabase
    private let peer: Peer
    private let now: @Sendable () -> ContinuousClock.Instant
    private let policy: @Sendable () async -> ExclusionList?
    private let verifiedOrigins: @Sendable () -> [Origin]
    private var online = false
    private var pending: Review?
    private var active: Approval?
    private var remaining = 0

    init(
        database: RecallDatabase,
        peer: Peer,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        policy: @escaping @Sendable () async -> ExclusionList?,
        verifiedOrigins: @escaping @Sendable () -> [Origin] = { [] }
    ) {
        self.database = database
        self.peer = peer
        self.now = now
        self.policy = policy
        self.verifiedOrigins = verifiedOrigins
    }

    func setOnline(_ value: Bool) {
        online = value
        if !value {
            pending = nil
            active = nil
        }
    }

    func review(_ scope: Scope) -> Review? {
        let duration = scope.until.timeIntervalSince(scope.since)
        guard online, scope.peer == peer,
            scope.bundle.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil, duration > 0,
            duration <= 86_400, !Task.isCancelled
        else { return nil }
        let review = Review(scope, expires: now() + .seconds(60))
        pending = review
        active = nil
        return review
    }

    func approve(_ review: Review) -> Approval? {
        guard online, review === pending, now() < review.expires, !Task.isCancelled else {
            return nil
        }
        pending = nil
        let approval = Approval(review.scope, now: now)
        active = approval
        remaining = 10
        return approval
    }

    func revoke(_ approval: Approval) {
        if approval === active { active = nil }
    }

    func valid(_ approval: Approval) -> Bool {
        online && approval === active && approval.isFresh && !Task.isCancelled
    }

    struct Prepared: Sendable {
        let hits: [Excerpt]
        let coverage =
            "Partial keyword search of verified native sources in the approved app, time and stream. "
            + "Browser pages, OCR and speech without source proof are omitted."
        fileprivate let deliver: @MainActor @Sendable (ExclusionList, () -> Void) -> Void

        @MainActor
        func enqueueIfCurrent(_ policy: ExclusionList, _ enqueue: () -> Void) {
            deliver(policy, enqueue)
        }
    }

    func search(_ query: String, scope: Scope, approval: Approval?) async -> [Excerpt]? {
        await prepare(query, scope: scope, approval: approval)?.hits
    }

    func prepare(_ query: String, scope: Scope, approval: Approval?) async -> Prepared? {
        guard let approval, valid(approval), scope == approval.scope, remaining > 0,
            (3...80).contains(query.utf8.count),
            query.wholeMatch(of: /[A-Za-z0-9]+( [A-Za-z0-9]+)*/) != nil
        else { return nil }
        remaining -= 1
        let database = self.database
        let verifiedOrigins = self.verifiedOrigins
        @Sendable func candidates() throws -> [Evidence] {
            switch scope.source {
            case .screen:
                return try database.moments.search(
                    query,
                    limit: 9,
                    app: scope.bundle,
                    since: scope.since,
                    until: scope.until
                ).compactMap { hit in
                    let row = hit.moment
                    guard row.source == .accessibility, row.url == nil,
                        row.bundleID == scope.bundle,
                        (row.updatedAt ?? row.timestamp) < scope.until
                    else { return nil }
                    return .screen(row)
                }
            case .speech(let stream):
                return try database.transcripts.search(
                    query,
                    limit: 9,
                    since: scope.since,
                    until: scope.until,
                    speaker: nil,
                    phrase: false,
                    stream: stream
                ).compactMap { hit in
                    let row = hit.record
                    guard row.stream == stream, row.id != nil, row.endedAt > row.startedAt
                    else { return nil }
                    return .speech(row)
                }
            }
        }

        guard let initial = try? candidates(), var current = await policy(), valid(approval)
        else { return nil }
        current.recordsPrivateWindows = false

        @Sendable func excerpt(_ evidence: Evidence, _ current: ExclusionList) -> Excerpt? {
            let matching = verifiedOrigins().filter { $0.nativeEvidence == evidence }
            guard matching.count == 1, let origin = matching.first else { return nil }
            let (start, end, text): (Date, Date, String)
            switch evidence {
            case .screen(let row):
                guard row.windowTitle == origin.title else { return nil }
                (start, end, text) = (row.timestamp, row.updatedAt ?? row.timestamp, row.text)
            case .speech(let row):
                (start, end, text) = (row.startedAt, row.endedAt, row.text)
            }
            guard start >= scope.since, start < scope.until, end >= start, end <= scope.until,
                origin.bundle == scope.bundle, !origin.isPrivate, origin.url == nil,
                !origin.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                text.utf8.count <= 4096,
                [ExclusionList.defaults, current].allSatisfy({
                    $0.exclusionReason(
                        bundleID: origin.bundle,
                        windowTitle: origin.title,
                        url: origin.url
                    ) == nil
                })
            else { return nil }
            let masked = MCPTools.outgoing(text)
            guard
                let line = masked.split(whereSeparator: { $0.isNewline }).first(where: {
                    $0.utf8.count <= 160 && $0.range(of: query, options: .caseInsensitive) != nil
                })
            else { return nil }
            return Excerpt(startedAt: start, snippet: String(line))
        }

        var selected: [(Evidence, Excerpt)] = []
        for evidence in initial {
            if let result = excerpt(evidence, current) { selected.append((evidence, result)) }
            if selected.count == 3 { break }
        }
        guard let retained = try? candidates(), valid(approval) else { return nil }
        let chosen = selected.filter { retained.contains($0.0) }
        return Prepared(hits: chosen.map { $0.1 }) { latest, enqueue in
            var policy = latest
            policy.recordsPrivateWindows = false
            try? database.withAvailableWriter {
                guard !Task.isCancelled, approval.isFresh else { return }
                for (evidence, hit) in chosen {
                    guard excerpt(evidence, policy) == hit else { return }
                    switch evidence {
                    case .screen(let row):
                        guard let id = try database.moments.rowID(for: row.id),
                            let live = try database.moments.moments(rowIDs: [id])[id],
                            live == row, live.text.utf8.elementsEqual(row.text.utf8)
                        else { return }
                    case .speech(let row):
                        guard let id = row.id,
                            let live = try database.transcripts.segments(ids: [id])[id],
                            live == row, live.text.utf8.elementsEqual(row.text.utf8)
                        else { return }
                    }
                }
                guard approval.isFresh, !Task.isCancelled else { return }
                enqueue()
            }
        }
    }
}
