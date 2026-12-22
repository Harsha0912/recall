import CoreGraphics
import RecallCore
import ScreenCaptureKit
import Testing
import os

@testable import RecallScreen

private let place = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let moved = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)

private func makeRule(steady: Bool = false, childWindows: Bool = false) -> RequestedPictureRule {
    RequestedPictureRule(steady: steady, childWindows: childWindows, place: place)
}

@Test func onlyOneRequestedPictureIsUnderWay() {
    var rule = makeRule()
    let first = rule.begins(isDelivering: true, at: place)
    let second = rule.begins(isDelivering: true, at: place)
    let delivers = rule.mayDeliver(at: place)
    let third = rule.begins(isDelivering: true, at: place)
    #expect(first && !second && delivers && third)
}

@Test(arguments: [(true, false), (false, true), (true, true)])
func noPictureIsRequestedFromASteadyStreamOrOneWithChildWindows(
    _ steady: Bool,
    _ childWindows: Bool
) {
    var rule = makeRule(steady: steady, childWindows: childWindows)
    let begins = rule.begins(isDelivering: true, at: place)
    #expect(!begins)
}

@Test func aStreamThatStoppedDeliveringRequestsNothing() {
    var rule = makeRule()
    let stopped = rule.begins(isDelivering: false, at: place)
    let running = rule.begins(isDelivering: true, at: place)
    #expect(!stopped && running)
}

@Test func aDisplayThatMovedRequestsAndDeliversNothing() {
    var rule = makeRule()
    let begins = rule.begins(isDelivering: true, at: place)
    let delivers = rule.mayDeliver(at: moved)
    let again = rule.begins(isDelivering: true, at: moved)
    let back = rule.begins(isDelivering: true, at: place)
    #expect(begins && !delivers && !again && back)
}

private func settings(steady: Bool = false) -> FrameSourceSettings {
    FrameSourceSettings(
        resolutionScale: 1,
        maxFramesPerSecond: 1,
        exclusions: .defaults,
        trial: VisualTrial(steadySampling: steady)
    )
}

private func builtRule(steady: Bool = false, childWindows: Bool = false) -> RequestedPictureRule {
    RequestedPictureRule(
        settings: settings(steady: steady),
        snapshots: DisplayStream.configuration(
            width: 1_000,
            height: 800,
            settings: settings(steady: steady),
            childWindows: childWindows
        ),
        startedAt: place
    )
}

@Test(arguments: [false, true], [false, true])
func theRuleFollowsTheSettingsAndWhatTheScreenshotShows(_ steady: Bool, _ childWindows: Bool) {
    var rule = builtRule(steady: steady, childWindows: childWindows)
    let begins = rule.begins(isDelivering: true, at: place)
    var isPossible = false
    if #available(macOS 14.2, *) { isPossible = true }
    #expect(begins == (isPossible && !steady && !childWindows))
}

@Test func theRuleKeepsThePlaceWhereTheStreamStarted() {
    var rule = builtRule()
    let begins = rule.begins(isDelivering: true, at: moved)
    #expect(!begins)
}

private final class Taker: Sendable {
    let requests: RequestedPictures
    private let current: OSAllocatedUnfairLock<CGRect>
    private let waiting = OSAllocatedUnfairLock(initialState: [RequestedPictures.Arrival]())
    private let sent = OSAllocatedUnfairLock(initialState: 0)

    init() {
        let current = OSAllocatedUnfairLock(initialState: place)
        self.current = current
        requests = RequestedPictures(makeRule()) { current.withLock { $0 } }
    }

    var taken: Int { waiting.withLock { $0.count } }
    var sentCount: Int { sent.withLock { $0 } }

    func moves(to place: CGRect) { current.withLock { $0 = place } }

    func ask(isDelivering: Bool = true) -> Bool {
        requests.ask(isDelivering: isDelivering) { arrived in
            waiting.withLock { $0.append(arrived) }
        } send: { [sent] _ in
            sent.withLock { $0 += 1 }
        }
    }

    func answer(_ frame: ScreenFrame?) {
        let arrived = waiting.withLock { $0.last }
        arrived?(frame)
    }
}

@Test func aRequestedPictureIsSentOnceItArrives() {
    let taker = Taker()
    #expect(taker.ask())
    #expect(!taker.ask())
    #expect(taker.taken == 1)
    taker.answer(squareFrame(x: 10, at: 0))
    #expect(taker.sentCount == 1)
    #expect(taker.ask())
    #expect(taker.taken == 2)
}

@Test func aDisplayThatMovedIsNotAskedAndItsPictureIsNotSent() {
    let taker = Taker()
    #expect(taker.ask())
    taker.moves(to: moved)
    taker.answer(squareFrame(x: 10, at: 0))
    #expect(taker.sentCount == 0)
    #expect(!taker.ask())
    #expect(taker.taken == 1)
}

@Test func aRequestThatFailedSendsNothingAndTheNextOneMayBegin() {
    let taker = Taker()
    #expect(!taker.ask(isDelivering: false))
    #expect(taker.taken == 0)
    #expect(taker.ask())
    taker.answer(nil)
    #expect(taker.sentCount == 0)
    #expect(taker.ask())
}

@Test func onlyPicturesDroppedByANeedlessClosingCountAsNeedless() {
    let ledger = FrameLedger(write: { _ in })
    ledger.closedEarly(dropping: 2)
    ledger.droppedEarly(1)
    ledger.hidEarly(needless: false, dropping: 1)
    #expect(ledger.snapshot.earlyHides == EarlyHides(closings: 1, pictures: 4))
    ledger.closedEarly(dropping: 3)
    ledger.droppedEarly(2)
    ledger.hidEarly(needless: true, dropping: 1)
    let both = EarlyHides(closings: 2, needless: 1, pictures: 10, needlessPictures: 6)
    #expect(ledger.snapshot.earlyHides == both)
}

@Test func aStopForgetsTheClosingBeforeIt() async {
    let ledger = FrameLedger(write: { _ in })
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: ledger,
        listWindows: { [] }
    )
    ledger.closedEarly(dropping: 3)
    await flow.stopped()
    ledger.closedEarly(dropping: 1)
    ledger.hidEarly(needless: true, dropping: 0)
    let counts = EarlyHides(closings: 2, needless: 1, pictures: 4, needlessPictures: 1)
    #expect(ledger.snapshot.earlyHides == counts)
}
