import CoreGraphics
import Testing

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
