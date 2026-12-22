import Foundation
import RecallStorage

struct SetAside {
    struct Clip {
        let segment: AudioSegment
        var tries = 0
        var failures = 0
        var unread = false
    }

    private struct Held {
        let segment: AudioSegment
        let behind: AudioSegment.Identity
    }

    struct Round {
        var retries: [AudioSegment]
        var succeeded: Bool
        var failed: Set<AudioSegment.Identity> = []
        var failuresInARow = 0
    }

    static let mostTries = 3
    static let mostFailuresInARow = 3

    private(set) var clips: [AudioSegment.Identity: Clip] = [:]
    private var held: [AudioSegment.Identity: Held] = [:]
    private var listenedTo: Set<AudioSegment.Identity> = []
    private var followsSuccess = false
    var round: Round?
    var retriesNext = false
    var mayBeBroken = false

    var waiting: Set<AudioSegment.Identity> { Set(clips.keys).union(held.keys) }

    mutating func startRound() {
        let retries = retriesNext ? Array(clips.values) : []
        round = Round(
            retries: retries.sorted {
                ($0.failures, $0.segment.startedAt) < ($1.failures, $1.segment.startedAt)
            }.map(\.segment),
            succeeded: followsSuccess
        )
        retriesNext = false
        followsSuccess = false
    }

    mutating func nextRetry() -> AudioSegment? {
        while let next = round?.retries.first {
            round?.retries.removeFirst()
            if let identity = next.identity, clips[identity] != nil { return next }
        }
        return nil
    }

    mutating func succeeded() -> Bool {
        round?.succeeded = true
        round?.failuresInARow = 0
        guard mayBeBroken else { return false }
        mayBeBroken = false
        retriesNext = true
        followsSuccess = true
        return true
    }

    mutating func put(
        _ segment: AudioSegment,
        _ identity: AudioSegment.Identity,
        unread: Bool
    ) {
        var clip = clips[identity] ?? Clip(segment: segment)
        clip.failures += 1
        clip.unread = unread
        clips[identity] = clip
        held[identity] = nil
        if unread { release(identity) }
    }

    mutating func hold(_ segment: AudioSegment, behind blocker: AudioSegment.Identity) {
        guard let identity = segment.identity else { return }
        release(identity)
        clips[identity] = nil
        held[identity] = Held(segment: segment, behind: blocker)
    }

    mutating func remove(_ identity: AudioSegment.Identity) {
        clips[identity] = nil
        held[identity] = nil
        listenedTo.remove(identity)
        release(identity)
    }

    mutating func release(_ blocker: AudioSegment.Identity) {
        held = held.filter { $0.value.behind != blocker }
    }

    mutating func countTries(of failed: Set<AudioSegment.Identity>) {
        for identity in failed where clips[identity] != nil {
            clips[identity]?.tries += 1
            if clips[identity]?.tries == Self.mostTries { release(identity) }
        }
    }

    func heldClip(behind blockers: Set<AudioSegment.Identity>) -> AudioSegment? {
        held.values.first { blockers.contains($0.behind) }?.segment
    }

    func blocker(of segment: AudioSegment) -> AudioSegment? {
        clips.values.filter { clip in
            !clip.unread && clip.tries < Self.mostTries
                && clip.segment.startedAt < segment.startedAt
                && Self.leads(clip.segment, to: segment.startedAt)
        }.map(\.segment).max { $0.endedAt < $1.endedAt }
    }

    mutating func toHear(before start: Date) -> [AudioSegment] {
        clips.values.map(\.segment).filter { segment in
            guard let identity = segment.identity, segment.startedAt < start,
                Self.leads(segment, to: start)
            else { return false }
            return listenedTo.insert(identity).inserted
        }
    }

    static func leads(_ segment: AudioSegment, to start: Date) -> Bool {
        start.timeIntervalSince(segment.endedAt) <= TranscriptRedactor.carriedSeconds
    }
}
