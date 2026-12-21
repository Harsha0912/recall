import Foundation
import Testing

@testable import RecallCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private struct OlderRecordingState: Decodable {
    let paused: Bool?
    let pausedUntil: Date?
    let callMode: Bool?
    let request: AppRequest?
}

@Test func anUpdateRequestIsTakenOnceAndOnlyByItsOwnLaunch() {
    let launch = UUID()
    let request = UpdateNowRequest(action: .install, requestedAt: start, launchID: launch)
    var other = UpdateNowInbox(alreadyThere: nil)
    var target = UpdateNowInbox(alreadyThere: nil)

    #expect(other.take(request, now: start.addingTimeInterval(1), launch: UUID()) == nil)
    #expect(target.take(request, now: start.addingTimeInterval(1), launch: launch) == request)
    #expect(target.take(request, now: start.addingTimeInterval(2), launch: launch) == nil)
    #expect(target.take(nil, now: start.addingTimeInterval(3), launch: launch) == nil)
}

@Test func anUpdateRequestLeftBeforeLaunchOrTooOldIsNeverReplayed() {
    let launch = UUID()
    let left = UpdateNowRequest(action: .install, requestedAt: start, launchID: launch)
    var restarted = UpdateNowInbox(alreadyThere: left)
    #expect(restarted.take(left, now: start.addingTimeInterval(1), launch: launch) == nil)

    let fromOldLaunch = UpdateNowRequest(
        action: .install,
        requestedAt: start.addingTimeInterval(5),
        launchID: UUID()
    )
    #expect(restarted.take(fromOldLaunch, now: start.addingTimeInterval(6), launch: launch) == nil)

    let life = UpdateNowRequest.lifetime
    #expect(life <= 15)
    var late = UpdateNowInbox(alreadyThere: nil)
    let stale = UpdateNowRequest(action: .cancel, requestedAt: start, launchID: launch)
    #expect(late.take(stale, now: start.addingTimeInterval(life + 1), launch: launch) == nil)
    var early = UpdateNowInbox(alreadyThere: nil)
    #expect(early.take(stale, now: start.addingTimeInterval(-life - 1), launch: launch) == nil)
    var edge = UpdateNowInbox(alreadyThere: nil)
    #expect(edge.take(stale, now: start.addingTimeInterval(life), launch: launch) == stale)
}

@Test func theControlFileKeepsThePauseWhenAnUpdateIsRequested() throws {
    var state = RecordingState(paused: true, pausedUntil: start.addingTimeInterval(900))
    state.callMode = true
    state.updateNow = UpdateNowRequest(action: .install, requestedAt: start, launchID: UUID())
    let data = try JSONEncoder().encode(state)

    let read = try JSONDecoder().decode(RecordingState.self, from: data)
    #expect(read == state)
    #expect(read.paused)
    #expect(read.pausedUntil == start.addingTimeInterval(900))
    #expect(read.request == nil)

    let older = try JSONDecoder().decode(OlderRecordingState.self, from: data)
    #expect(older.paused == true)
    #expect(older.pausedUntil == start.addingTimeInterval(900))
    #expect(older.callMode == true)
    #expect(older.request == nil)
}

@Test func olderAndDamagedUpdateFieldsNeverMakeTheControlFileUnreadable() throws {
    let older = Data(#"{"paused": true, "callMode": true}"#.utf8)
    let read = try JSONDecoder().decode(RecordingState.self, from: older)
    #expect(read.paused)
    #expect(read.updateNow == nil)

    for field in [
        #""updateNow": {"action": "explode", "requestedAt": 0, "launchID": "nope"}"#,
        #""updateNow": "install""#,
        #""updateNow": {"action": "install"}"#,
    ] {
        let damaged = Data(#"{"paused": true, "#.utf8) + Data(field.utf8) + Data("}".utf8)
        let state = try JSONDecoder().decode(RecordingState.self, from: damaged)
        #expect(state.paused)
        #expect(state.updateNow == nil)
    }

    let reusedKind = Data(
        #"{"paused": false, "request": {"kind": "update-now", "requestedAt": 0}}"#.utf8
    )
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(RecordingState.self, from: reusedKind)
    }
}
