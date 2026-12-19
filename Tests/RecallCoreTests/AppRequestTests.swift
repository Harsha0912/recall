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

@Test func aRequestForOneLaunchIsTakenOnlyByThatLaunch() {
    let launch = UUID()
    let other = UUID()
    let request = AppRequest(kind: .quit, requestedAt: start, launchID: launch)
    let now = start.addingTimeInterval(1)
    var otherApp = AppRequestInbox(alreadyThere: nil)
    var unknownApp = AppRequestInbox(alreadyThere: nil)
    var targetApp = AppRequestInbox(alreadyThere: nil)

    #expect(otherApp.take(request, now: now, launch: other) == nil)
    #expect(unknownApp.take(request, now: now) == nil)
    #expect(targetApp.take(request, now: now, launch: launch) == request)
    let anyApp = AppRequest(kind: .quit, requestedAt: start.addingTimeInterval(2))
    #expect(otherApp.take(anyApp, now: now, launch: other) == anyApp)
}

@Test func aRequestForOneLaunchIsActedOnOnceAndNeverByALaterLaunch() {
    let launch = UUID()
    let request = AppRequest(kind: .quit, requestedAt: start, launchID: launch)
    var inbox = AppRequestInbox(alreadyThere: nil)

    #expect(inbox.take(request, now: start.addingTimeInterval(1), launch: launch) == request)
    #expect(inbox.take(request, now: start.addingTimeInterval(2), launch: launch) == nil)
    var late = AppRequestInbox(alreadyThere: nil)
    #expect(late.take(request, now: start.addingTimeInterval(61), launch: launch) == nil)
    var relaunched = AppRequestInbox(alreadyThere: request)
    #expect(relaunched.take(request, now: start.addingTimeInterval(1), launch: UUID()) == nil)
    var sameFolder = AppRequestInbox(alreadyThere: nil)
    #expect(sameFolder.take(request, now: start.addingTimeInterval(1), launch: UUID()) == nil)
}

@Test func onlyARequestForOneLaunchWritesTheLaunch() throws {
    var state = RecordingState()
    state.request = AppRequest(kind: .quit, requestedAt: start)
    let plain = try JSONEncoder().encode(state)

    #expect(!String(decoding: plain, as: UTF8.self).contains("launchID"))
    state.request = AppRequest(kind: .quit, requestedAt: start, launchID: UUID())
    let targeted = try JSONEncoder().encode(state)
    #expect(try JSONDecoder().decode(RecordingState.self, from: targeted).request == state.request)
}
