import CoreVideo
import Foundation
import Testing

@testable import RecallScreen

private let start = ContinuousClock.now

private func at(_ seconds: TimeInterval) -> ContinuousClock.Instant {
    start + .milliseconds(Int((seconds * 1_000).rounded()))
}

private func hold(_ times: [TimeInterval], maxItems: Int = 100) -> FrameHold<TimeInterval> {
    var hold = FrameHold<TimeInterval>(maxItems: maxItems)
    for time in times {
        hold.add(time, capturedAt: at(time))
    }
    return hold
}

@Test func aFrameIsReleasedOnlyByASurveyThatStartedAfterItWasCaptured() {
    var frames = hold([0.5, 1.5, 2.5])
    #expect(
        frames.surveyFinished(startedAt: at(2), appliedAt: nil, tightened: false) == [0.5, 1.5]
    )
    #expect(frames.count == 1)
    #expect(frames.surveyFinished(startedAt: at(4), appliedAt: at(5), tightened: false) == [2.5])
    #expect(frames.dropped == 0)
}

@Test func aSurveyThatLeavesOutANewWindowDropsWhatItHeldAndWhatTheOldFilterCaught() {
    var frames = hold([0.5, 1.5, 2.5])
    #expect(frames.surveyFinished(startedAt: at(2), appliedAt: at(3), tightened: true).isEmpty)
    #expect(frames.count == 0)
    frames.add(4.9, capturedAt: at(4.9))
    frames.add(5.1, capturedAt: at(5.1))
    #expect(frames.heldTimes == [at(5.1)])
    #expect(frames.dropped == 4)
}

@Test func framesAroundAWindowCreatedEventAreDroppedUntilTheRebuiltFilterIsIn() {
    var frames = hold([0.5, 1.5, 2.5, 3.2])
    frames.windowAppeared(at: at(3.6))
    #expect(frames.heldTimes == [at(0.5), at(1.5), at(2.5)])
    frames.add(3.9, capturedAt: at(3.9))
    #expect(frames.count == 3)

    #expect(frames.surveyFinished(startedAt: at(1), appliedAt: nil, tightened: false) == [0.5])
    frames.add(4.4, capturedAt: at(4.4))
    #expect(frames.count == 2)

    let released = frames.surveyFinished(startedAt: at(3.7), appliedAt: at(5.2), tightened: false)
    #expect(released == [1.5, 2.5])
    frames.add(5.0, capturedAt: at(5.0))
    frames.add(5.3, capturedAt: at(5.3))
    #expect(frames.heldTimes == [at(5.3)])
    #expect(frames.dropped == 4)
}

@Test func theHoldThinsFramesPastItsLimitAndKeepsTheNewest() {
    var frames = FrameHold<TimeInterval>(maxItems: 2, maxBytes: 250)
    frames.add(1, capturedAt: at(1), bytes: 100)
    frames.add(2, capturedAt: at(2), bytes: 100)
    frames.add(3, capturedAt: at(3), bytes: 100)
    #expect(frames.heldTimes == [at(1), at(3)])
    frames.add(4, capturedAt: at(4), bytes: 200)
    #expect(frames.heldTimes == [at(4)])
    #expect(frames.drops == [.holdFull: 3])
}

@Test func aSurveySlowerThanTheHoldStillReleasesFramesFromBeforeItStarted() {
    var frames = FrameHold<TimeInterval>(maxItems: 11)
    let times = (0..<30).map { Double($0) + 0.25 }
    for time in times {
        frames.add(time, capturedAt: at(time))
    }
    let released = frames.surveyFinished(startedAt: at(5), appliedAt: nil, tightened: false)
    #expect(!released.isEmpty)
    #expect(released.allSatisfy { $0 <= 5 })
    #expect(frames.count + released.count == 11)
    #expect(frames.heldTimes.last == at(29.25))
}

@Test func whatTheHoldCostsAtOneFrameASecondWithTwoSecondSurveys() {
    enum Step {
        case frame(TimeInterval)
        case event(TimeInterval)
        case finish(start: TimeInterval, end: TimeInterval, changed: Bool, tightened: Bool)

        var time: TimeInterval {
            switch self {
            case .frame(let time), .event(let time): time
            case .finish(_, let end, _, _): end
            }
        }
    }
    let duration = 1.5
    var steps = (0..<60).map { Step.frame(Double($0) + 0.25) }
    let starts: [(TimeInterval, Bool, Bool)] = [
        (0, false, false), (3.5, false, false), (7, false, false), (10.5, false, false),
        (14, false, false), (17.5, false, false), (20.61, true, false), (24.11, false, false),
        (27.61, false, false), (30.61, true, true), (34.11, false, false),
        (37.61, false, false), (41.11, false, false), (44.61, false, false),
        (48.11, false, false), (51.61, false, false), (55.11, false, false),
        (58.61, false, false), (62.11, false, false),
    ]
    steps += starts.map {
        .finish(start: $0.0, end: $0.0 + duration, changed: $0.1, tightened: $0.2)
    }
    steps += [.event(20.6), .event(30.6)]
    steps.sort { $0.time < $1.time }

    var frames = FrameHold<TimeInterval>(maxItems: 11)
    var delays: [TimeInterval] = []
    for step in steps {
        switch step {
        case .frame(let time): frames.add(time, capturedAt: at(time))
        case .event(let time): frames.windowAppeared(at: at(time))
        case .finish(let start, let end, let changed, let tightened):
            let released = frames.surveyFinished(
                startedAt: at(start),
                appliedAt: changed ? at(end) : nil,
                tightened: tightened
            )
            delays += released.map { end - $0 }
        }
    }
    #expect(frames.dropped == 8)
    #expect(delays.count == 52)
    #expect(abs((delays.max() ?? 0) - 4.86) < 0.001)
    #expect(abs(delays.reduce(0, +) / Double(delays.count) - 3.2) < 0.2)
}

@Test func aHeldFrameIsACopyWithTheSamePicture() throws {
    let frame = squareFrame(x: 60, at: 3)
    let copy = try #require(PixelBuffers.copy(frame.pixelBuffer))
    #expect(copy !== frame.pixelBuffer)
    #expect(LumaThumbnail(pixelBuffer: copy) == LumaThumbnail(pixelBuffer: frame.pixelBuffer))
    #expect(CVPixelBufferGetPixelFormatType(copy) == PixelFormat.screen)
}
