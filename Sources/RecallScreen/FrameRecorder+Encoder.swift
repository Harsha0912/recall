import Foundation

public enum EncoderTrouble: Error, Equatable, CustomStringConvertible {
    case notAnswering
    case notReady

    public var description: String {
        switch self {
        case .notAnswering: "the video encoder stopped answering"
        case .notReady: "the video encoder took no more pictures"
        }
    }
}

struct EncoderWait: Sendable {
    static let warning: Duration = .seconds(20)

    var now: @Sendable () -> SuspendingClock.Instant = { .now }
}

struct EncoderCall {
    let since: SuspendingClock.Instant
    let holdsQueue: Bool
    var isLogged = false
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
        defer { encoderCalls[id] = nil }
        return try await work()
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
        }
    }

    func encoderNote() -> String? {
        let trouble: EncoderTrouble
        if lateCalls().contains(where: { $0.holdsQueue || !capturing }) {
            trouble = .notAnswering
        } else if isRefusing,
            openSegments.keys.allSatisfy({ refusedPictures[$0]?.isLasting == true })
        {
            trouble = .notReady
        } else {
            return nil
        }
        return "stopped (\(trouble), text in pictures isn't read either)"
    }

    func encoderFailure() -> String? {
        if !lateCalls().isEmpty { return "could not save video: \(EncoderTrouble.notAnswering)" }
        return isRefusing ? "could not encode a frame: \(EncoderTrouble.notReady)" : nil
    }

    private var isRefusing: Bool { refusedPictures.values.contains(where: \.isLasting) }

    private func lateCalls() -> [EncoderCall] {
        let now = encoderWait.now()
        let late = encoderCalls.filter { now - $0.value.since >= EncoderWait.warning }
        for (id, call) in late where !call.isLogged {
            encoderCalls[id]?.isLogged = true
            ledger.encoderSilent(for: now - call.since)
        }
        return Array(late.values)
    }
}
