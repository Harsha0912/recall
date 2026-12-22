import Foundation

struct StuckCaptureWatch: Sendable {
    enum Outcome: Sendable {
        case heardSound
        case onlyZeros
        case failed
    }

    static let suspectAfter: Duration = .seconds(5)
    static let soundThatClearsWaits: Duration = .seconds(5)
    static let waits: [Duration] = [
        .seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(600),
    ]

    private var zerosFrom: ContinuousClock.Instant?
    private var zerosUntil: ContinuousClock.Instant?
    private var playingFrom: ContinuousClock.Instant?
    private var heardSound: Duration = .zero
    private var waitStep = 0
    private var nextTry: ContinuousClock.Instant?
    private(set) var isTrying = false

    mutating func heard(_ piece: AudioSamples) {
        guard !piece.samples.isEmpty else { return }
        guard piece.samples.allSatisfy({ $0 == 0 }) else {
            zerosFrom = nil
            zerosUntil = nil
            heardSound += .seconds(piece.seconds)
            if heardSound >= Self.soundThatClearsWaits { waitStep = 0 }
            return
        }
        heardSound = .zero
        if zerosFrom == nil { zerosFrom = piece.heardAt }
        zerosUntil = piece.heardUntil
    }

    mutating func allowedAppPlays(_ plays: Bool, at time: ContinuousClock.Instant) {
        guard plays else {
            playingFrom = nil
            return
        }
        if playingFrom == nil { playingFrom = time }
    }

    var isSuspect: Bool {
        guard let zerosFrom, let zerosUntil, let playingFrom else { return false }
        return zerosUntil - max(zerosFrom, playingFrom) >= Self.suspectAfter
    }

    func shouldTry(at time: ContinuousClock.Instant) -> Bool {
        guard isSuspect, !isTrying else { return false }
        return nextTry.map { time >= $0 } ?? true
    }

    mutating func beginTry() {
        isTrying = true
    }

    mutating func endTry(_ outcome: Outcome, at time: ContinuousClock.Instant) {
        guard isTrying else { return }
        isTrying = false
        nextTry = time + Self.waits[waitStep]
        waitStep = min(waitStep + 1, Self.waits.count - 1)
        if outcome == .heardSound {
            zerosFrom = nil
            zerosUntil = nil
        }
    }

    mutating func pause() {
        zerosFrom = nil
        zerosUntil = nil
        playingFrom = nil
        heardSound = .zero
        isTrying = false
    }

    static func allowedAppPlays(
        in processes: [AudioProcess],
        excluding excluded: [ListedApp],
        ownProcessID: Int32
    ) -> Bool {
        processes.contains { process in
            guard process.isRunningOutput, !process.descends(from: ownProcessID) else {
                return false
            }
            return !excluded.contains { app in
                let wanted = app.bundleID.lowercased()
                let id = process.bundleID.lowercased()
                return process.descends(from: app.processID)
                    || (!wanted.isEmpty && (id == wanted || id.hasPrefix(wanted + ".")))
            }
        }
    }
}
