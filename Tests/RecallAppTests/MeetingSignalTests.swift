import Foundation
import IOKit.pwr_mgt
import Testing

@testable import RecallApp

private final class MeetingSignalFixtureSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [MeetingSignalSnapshot?]

    init(_ snapshots: [MeetingSignalSnapshot?]) {
        self.snapshots = snapshots
    }

    func next() -> MeetingSignalSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return snapshots.isEmpty ? nil : snapshots.removeFirst()
    }
}

private func meetingFixture(
    app: MeetingApp = .teams,
    input: Bool = true,
    output: Bool = true,
    name: String = "Microsoft Teams Call in progress",
    assertionPID: Int32 = 42,
    type: String = "PreventUserIdleDisplaySleep",
    level: Int = Int(kIOPMAssertionLevelOn),
    extra: [MeetingSignalProcess] = [],
    assertionCount: Int = 1
) -> MeetingSignalSnapshot {
    MeetingSignalSnapshot(
        processes: [
            MeetingSignalProcess(
                endpoint: MeetingEndpoint(app: app, pid: 42),
                input: input,
                output: output
            )
        ] + extra,
        assertions: Array(
            repeating: MeetingSignalAssertion(
                pid: assertionPID,
                name: name,
                type: type,
                level: level
            ),
            count: assertionCount
        )
    )
}

private func meetingRead(_ snapshot: MeetingSignalSnapshot?, enabled: Set<MeetingApp> = [.teams])
    -> MeetingSignal
{
    MeetingSignalReader(sample: { snapshot }).read(enabled: enabled)
}

@Test func meetingOptOutDoesNotReadSources() {
    let reader = MeetingSignalReader(sample: {
        Issue.record("Disabled detection accessed a source")
        return nil
    })
    #expect(reader.read(enabled: []) == .uncertain)
}

@Test func meetingConfirmsOnlyExactCallEvidenceAndDuplexActivity() {
    #expect(meetingRead(meetingFixture()) == .confirmed(MeetingEndpoint(app: .teams, pid: 42)))
    #expect(
        meetingRead(meetingFixture(app: .webex, name: "On a call"), enabled: [.webex])
            == .confirmed(MeetingEndpoint(app: .webex, pid: 42))
    )
    #expect(meetingRead(meetingFixture(output: false)) == .uncertain)
    #expect(meetingRead(meetingFixture(assertionPID: 43)) == .uncertain)
    #expect(meetingRead(meetingFixture(type: "PreventUserIdleSystemSleep")) == .uncertain)
    #expect(meetingRead(meetingFixture(assertionCount: 2)) == .uncertain)
}

@Test func meetingSettingsAndGenericEvidenceCanOnlyOffer() {
    let possible = MeetingSignal.possible(MeetingEndpoint(app: .teams, pid: 42))
    #expect(meetingRead(meetingFixture(assertionCount: 0)) == possible)
    #expect(meetingRead(meetingFixture(name: "Video Wake Lock")) == possible)
    #expect(meetingRead(meetingFixture(name: "test call")) == possible)
    #expect(meetingRead(meetingFixture(level: 0)) == possible)
    #expect(meetingRead(meetingFixture(name: "Microsoft Teams Call in progress test")) == possible)
    #expect(
        meetingRead(meetingFixture(app: .zoom, name: "Describe Activity Type"), enabled: [.zoom])
            == .possible(MeetingEndpoint(app: .zoom, pid: 42))
    )
}

@Test func meetingUnavailableAndCompetingCallsNeverConfirm() {
    #expect(meetingRead(nil) == .uncertain)
    #expect(meetingRead(meetingFixture(input: false)) == .uncertain)
    #expect(meetingRead(meetingFixture(input: false, output: false)) == .uncertain)
    #expect(meetingRead(meetingFixture(input: false, assertionCount: 0)) == .uncertain)
    #expect(meetingRead(meetingFixture(input: false, output: false, assertionCount: 0)) == .none)
    #expect(meetingRead(meetingFixture(), enabled: [.webex]) == .uncertain)
    let other = MeetingSignalProcess(
        endpoint: MeetingEndpoint(app: .webex, pid: 43),
        input: true,
        output: true
    )
    #expect(meetingRead(meetingFixture(extra: [other])) == .uncertain)
    let second = MeetingSignalProcess(
        endpoint: MeetingEndpoint(app: .teams, pid: 43),
        input: true,
        output: true
    )
    #expect(meetingRead(meetingFixture(extra: [second])) == .uncertain)
}

@Test func meetingChangingOrDisappearingEvidenceNeverConfirms() {
    let changing = MeetingSignalFixtureSequence([meetingFixture(), meetingFixture(output: false)])
    #expect(MeetingSignalReader(sample: { changing.next() }).read(enabled: [.teams]) == .uncertain)
    let disappearing = MeetingSignalFixtureSequence([meetingFixture(), nil])
    #expect(
        MeetingSignalReader(sample: { disappearing.next() }).read(enabled: [.teams]) == .uncertain
    )
    let empty = MeetingSignalSnapshot(processes: [], assertions: [])
    #expect(meetingRead(empty) == .none)
}

@Test func meetingCatalogIsRestrictedToNativeAppIdentities() {
    #expect(
        Set(MeetingApp.allCases.compactMap(\.bundleID)) == [
            "com.microsoft.teams2", "us.zoom.xos", "Cisco-Systems.Spark",
        ]
    )
    #expect(MeetingApp.teams.displayName == "Microsoft Teams")
    #expect(MeetingApp.zoom.displayName == "Zoom")
    #expect(MeetingApp.webex.displayName == "Webex")
    #expect(MeetingApp.meet.displayName == "Google Meet")
    #expect(MeetingApp.meet.bundleID == nil)
}

@Test func meetingSignalKeepsAStoppedCallSuppressedAcrossMicrophoneGaps() {
    var consent = MeetingConsent()
    let settings: [MeetingApp: MeetingPreference] = [.teams: .always]
    let endpoint = MeetingEndpoint(app: .teams, pid: 42)
    let signal = meetingRead(meetingFixture())
    #expect(signal == .confirmed(endpoint))
    consent.observe(signal, preferences: settings)
    #expect(consent.active == endpoint)
    consent.stop()
    consent.observe(meetingRead(meetingFixture(input: false)), preferences: settings)
    consent.observe(signal, preferences: settings)
    #expect(consent.active == nil)
    let disabled = meetingRead(meetingFixture(), enabled: [.webex])
    consent.observe(disabled, preferences: [.webex: .ask])
    consent.observe(meetingRead(meetingFixture(), enabled: []), preferences: [:])
    consent.observe(signal, preferences: settings)
    #expect(consent.active == nil)
    consent.observe(
        meetingRead(MeetingSignalSnapshot(processes: [], assertions: [])),
        preferences: settings
    )
    consent.observe(signal, preferences: settings)
    #expect(consent.active == endpoint)
    #expect(meetingRead(meetingFixture(level: 1)) == .uncertain)
    #expect(meetingRead(meetingFixture(level: 17)) == .uncertain)
}
