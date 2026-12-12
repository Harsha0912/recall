import Foundation
import Testing

@testable import RecallCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@Test func aNewRequestIsHandedOverOnce() {
    var inbox = AppRequestInbox(alreadyThere: nil)
    let request = AppRequest(kind: .serverOn, requestedAt: start)

    #expect(inbox.take(request, now: start.addingTimeInterval(1)) == request)
    #expect(inbox.take(request, now: start.addingTimeInterval(2)) == nil)
    #expect(inbox.take(nil, now: start.addingTimeInterval(3)) == nil)
}

@Test func aRequestLeftFromBeforeTheAppStartedIsNotActedOn() {
    let old = AppRequest(kind: .quit, requestedAt: start)
    var inbox = AppRequestInbox(alreadyThere: old)

    #expect(inbox.take(old, now: start.addingTimeInterval(1)) == nil)
    let fresh = AppRequest(kind: .quit, requestedAt: start.addingTimeInterval(5))
    #expect(inbox.take(fresh, now: start.addingTimeInterval(6)) == fresh)
}

@Test func aRequestOlderThanAMinuteIsDropped() {
    var inbox = AppRequestInbox(alreadyThere: nil)
    let stale = AppRequest(kind: .quit, requestedAt: start)

    #expect(inbox.take(stale, now: start.addingTimeInterval(61)) == nil)
    #expect(inbox.take(stale, now: start.addingTimeInterval(1)) == nil)
}

@Test func theControlFileCarriesARequestAndOlderFilesStillRead() throws {
    var state = RecordingState()
    state.request = AppRequest(kind: .serverOff, requestedAt: start)
    let data = try JSONEncoder().encode(state)

    #expect(try JSONDecoder().decode(RecordingState.self, from: data).request == state.request)
    let older = Data(#"{"paused": true}"#.utf8)
    #expect(try JSONDecoder().decode(RecordingState.self, from: older).request == nil)
}
