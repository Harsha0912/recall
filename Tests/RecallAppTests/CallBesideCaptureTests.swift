import Foundation
import IOKit.pwr_mgt
import Testing

@testable import RecallApp

struct CallBesideCaptureTests {
    private typealias User = MeetingSignalHardware.SoundUser

    private let capture = "/usr/libexec/replayd"

    private func signal(
        _ app: MeetingApp,
        beside others: [(user: User, path: String?)],
        after changed: [(user: User, path: String?)]? = nil
    ) -> MeetingSignal {
        let bundle = app.bundleID ?? "com.google.Chrome.helper"
        let caller = User(pid: 42, bundle: bundle, input: true, output: true)
        func snapshot(_ others: [(user: User, path: String?)]) -> MeetingSignalSnapshot? {
            let paths = Dictionary(uniqueKeysWithValues: others.map { ($0.user.pid, $0.path) })
            let activity = MeetingSignalHardware.activity(
                of: others.map(\.user) + [caller],
                meet: app == .meet,
                path: { paths[$0] ?? "/Applications/Call.app/Contents/MacOS/Call" },
                runs: { $0 == 42 && $1 == bundle },
                browser: { pid, _ in
                    pid == 42 ? MeetSource(browser: .chrome, pid: 42, audio: 42) : nil
                }
            )
            guard let activity else { return nil }
            let call = MeetingEndpoint(app: app, pid: 42, call: 7)
            return MeetingSignalSnapshot(
                processes: activity.processes,
                assertions: app.callAssertionName.map {
                    [
                        MeetingSignalAssertion(
                            pid: 42,
                            name: $0,
                            type: "PreventUserIdleDisplaySleep",
                            level: Int(kIOPMAssertionLevelOn)
                        )
                    ]
                } ?? [],
                meet: MeetCheck(call: app == .meet ? call : nil),
                zoomCalls: app == .zoom ? [call] : []
            )
        }
        let samples = [snapshot(others), snapshot(changed ?? others)]
        let turn = Turn()
        return MeetingSignalReader(sample: { samples[turn.next()] }).read(enabled: [app])
    }

    private final class Turn: @unchecked Sendable {
        private let lock = NSLock()
        private var value = -1
        func next() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
    }

    private func isConfirmed(_ signal: MeetingSignal, _ app: MeetingApp) -> Bool {
        guard case .confirmed(let endpoint) = signal else { return false }
        return endpoint.app == app && endpoint.pid == 42
    }

    @Test(arguments: MeetingApp.allCases, ["com.apple.replayd", "", nil] as [String?])
    func aCallStaysConfirmedWhileMacOSRecordsForRecall(_ app: MeetingApp, bundle: String?) {
        for output in [false, true] {
            let user = User(pid: 9, bundle: bundle, input: true, output: output)
            #expect(isConfirmed(signal(app, beside: [(user, capture)]), app))
            #expect(isConfirmed(signal(app, beside: [], after: [(user, capture)]), app))
        }
        #expect(isConfirmed(signal(app, beside: []), app))
    }

    @Test(arguments: MeetingApp.allCases)
    func anyOtherProgramWithAnOpenInputStillMakesACallUnclear(_ app: MeetingApp) {
        let recorder = User(pid: 8, bundle: "com.apple.replayd", input: true, output: false)
        for (bundle, path) in [
            ("com.example.call", "/Applications/Other.app/Contents/MacOS/Other"),
            ("com.apple.replayd", "/tmp/replayd"),
            ("com.apple.replayd", "/tmp/usr/libexec/replayd"),
            ("com.apple.replayd", "/usr/libexec/replayd/other"),
            ("com.apple.replayd", nil),
            ("com.apple.avconferenced", "/usr/libexec/avconferenced"),
        ] as [(String, String?)] {
            let user = User(pid: 9, bundle: bundle, input: true, output: true)
            #expect(signal(app, beside: [(user, path)]) == .uncertain)
            #expect(signal(app, beside: [(recorder, capture), (user, path)]) == .uncertain)
        }
    }

    @Test func captureAloneIsNotACall() {
        let user = User(pid: 9, bundle: "com.apple.replayd", input: true, output: false)
        let activity = MeetingSignalHardware.activity(
            of: [user],
            meet: true,
            path: { _ in capture }
        )
        #expect(activity?.processes.isEmpty == true)
        #expect(activity?.meets.isEmpty == true)
    }

    @Test func theProgramIsKnownByWhereItRuns() {
        #expect(MeetingSignalHardware.capturePath == capture)
        let own = MeetingSignalHardware.path(of: ProcessInfo.processInfo.processIdentifier)
        #expect(own?.hasPrefix("/") == true)
        #expect(own != capture)
        #expect(MeetingSignalHardware.path(of: -1) == nil)
    }
}
