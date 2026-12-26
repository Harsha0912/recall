import Foundation

public enum EncoderTrouble: Error, Equatable, CustomStringConvertible {
    case notAnswering
    case notReady
    case tooManyStuck
    case recovered

    public var description: String {
        switch self {
        case .notAnswering: "the video encoder stopped answering"
        case .notReady: "the video encoder took no more pictures"
        case .tooManyStuck: "the video encoder stopped answering too often, reopen Recall"
        case .recovered: "the video encoder stopped answering, recording again"
        }
    }
}

struct EncoderWait: Sendable {
    static let warning: Duration = .seconds(20)
    static let limit: Duration = .seconds(60)
    static let mostStuck = 3

    var now: @Sendable () -> SuspendingClock.Instant = { .now }
    var sleep: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(until: .now + $0, clock: .suspending)
    }
}

struct EncoderCall {
    let since: SuspendingClock.Instant
    let holdsQueue: Bool
    var isLogged = false
    var isGivenUp = false
}

struct RefusedPictures {
    static let fewest = 3

    let first: SuspendingClock.Instant
    var last: SuspendingClock.Instant
    var count = 0

    var isLasting: Bool { count >= Self.fewest && last - first >= EncoderWait.warning }
}

extension FrameRecorder {
    func encoded<Value: Sendable>(
        holdsQueue: Bool = true,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let id = UUID()
        encoderCalls[id] = EncoderCall(since: encoderWait.now(), holdsQueue: holdsQueue)
        do {
            return try await CaptureDeadline(sleep: encoderWait.sleep).run(
                within: EncoderWait.limit
            ) {
                do {
                    let value = try await work()
                    await self.encoderAnswered(id)
                    return value
                } catch {
                    await self.encoderAnswered(id)
                    throw error
                }
            }
        } catch FrameSourceError.notAnswering {
            encoderCalls[id]?.isGivenUp = true
            throw EncoderTrouble.notAnswering
        }
    }

    private func encoderAnswered(_ id: UUID) {
        encoderCalls[id] = nil
    }

    var hasTooManyStuck: Bool {
        encoderCalls.values.filter(\.isGivenUp).count >= EncoderWait.mostStuck
    }

    func giveUp(_ segment: OpenSegment, endingAt end: Date) {
        segment.cancel()
        ledger.videoGivenUp(seconds: max(0, end.timeIntervalSince(segment.startedAt)))
    }

    func pictureKept() {
        guard let lastFailure, !hasTooManyStuck,
            lastFailure.contains("\(EncoderTrouble.notAnswering)")
        else { return }
        self.lastFailure = "could not save video: \(EncoderTrouble.recovered)"
    }

    func appended(_ frame: ScreenFrame, to segment: OpenSegment) async throws -> Bool {
        let displayID = frame.displayID
        do {
            let isKept = try await encoded { try await segment.append(frame) }
            if isKept { refusedPictures[displayID] = nil }
            return isKept
        } catch EncoderTrouble.notReady {
            let now = encoderWait.now()
            var refused = refusedPictures[displayID] ?? RefusedPictures(first: now, last: now)
            refused.last = now
            refused.count += 1
            refusedPictures[displayID] = refused
            return false
        } catch EncoderTrouble.notAnswering {
            if openSegments[displayID] === segment { openSegments[displayID] = nil }
            keeper.forget(displayID: displayID)
            guard !segment.isCancelled else { return false }
            giveUp(segment, endingAt: frame.capturedAt)
            missed?.droppedLate(frame)
            throw EncoderTrouble.notAnswering
        }
    }

    func encoderNote() -> String? {
        let note = ", text in pictures isn't read either)"
        if let since = lateCalls().filter({ $0.holdsQueue || !capturing }).map(\.since).min() {
            let left = EncoderWait.limit - (encoderWait.now() - since)
            return "stopped (\(EncoderTrouble.notAnswering)" + note
                + ", trying again in \(max(1, left.components.seconds)) s"
        }
        let trouble: EncoderTrouble
        if hasTooManyStuck, openSegments.isEmpty {
            trouble = .tooManyStuck
        } else if isRefusing,
            openSegments.keys.allSatisfy({ refusedPictures[$0]?.isLasting == true })
        {
            trouble = .notReady
        } else {
            return nil
        }
        return "stopped (\(trouble)" + note
    }

    func encoderFailure() -> String? {
        if !lateCalls().isEmpty { return "could not save video: \(EncoderTrouble.notAnswering)" }
        return isRefusing ? "could not encode a frame: \(EncoderTrouble.notReady)" : nil
    }

    private var isRefusing: Bool { refusedPictures.values.contains(where: \.isLasting) }

    private func lateCalls() -> [EncoderCall] {
        let now = encoderWait.now()
        let late = encoderCalls.filter {
            !$0.value.isGivenUp && now - $0.value.since >= EncoderWait.warning
        }
        for (id, call) in late where !call.isLogged {
            encoderCalls[id]?.isLogged = true
            ledger.encoderSilent(for: now - call.since)
        }
        return Array(late.values)
    }
}
