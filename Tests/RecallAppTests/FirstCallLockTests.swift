import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

@MainActor
private final class StandInSession: SystemStateSource {
    var locked: Bool?
    private var deliver: (SystemEvent, SleepAcknowledgement?) -> Void = { _, _ in }

    func start(deliver: @escaping @MainActor (SystemEvent, SleepAcknowledgement?) -> Void) {
        self.deliver = deliver
    }

    func stop() {}

    func probe() -> SessionProbe {
        SessionProbe(screenLocked: locked, onConsole: true, displayAsleep: false)
    }

    func send(_ event: SystemEvent) { deliver(event, nil) }
}

private final class StandInLockStore: LockCheckStore {
    private var saved: LockCheckCalibration?
    func read() -> LockCheckCalibration? { saved }
    func write(_ calibration: LockCheckCalibration?) { saved = calibration }
}

private final class StandInBuild: SystemBuildSource {
    private let name: String
    init(_ name: String) { self.name = name }
    func build() -> String? { name }
}

@MainActor
private final class NewMac {
    let folder = temporaryFolder("recall-first-call")
    let session = StandInSession()
    let coordinator: LifecycleCoordinator
    let meetings: MeetingController
    let teams = MeetingEndpoint(app: .teams, pid: 12)

    init(
        _ preferences: [MeetingApp: MeetingPreference] = [.teams: .ask],
        store: StandInLockStore = StandInLockStore(),
        macOS: String = "before"
    ) {
        let coordinator = LifecycleCoordinator(
            gate: AwayGate(),
            control: RecordingControl(dataDirectory: folder),
            lockCheckStore: store,
            builds: StandInBuild(macOS)
        )
        self.coordinator = coordinator
        meetings = MeetingController(
            preferences: preferences,
            eligible: { coordinator.confirmedSession },
            save: { _, _ in },
            renew: { _, _ in true },
            endAudio: {},
            schedulesChecks: false
        )
        coordinator.attach(session)
    }

    func callIsUp() -> Bool {
        guard let check = meetings.beginCheck() else { return false }
        meetings.complete(check, signal: .possible(teams))
        return meetings.status.offer != nil
    }

    func menu(callMode: Bool = false) -> [String] {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.control.callMode = callMode
        state.meeting = meetings.status
        state.meetingNeedsLock = meetings.needsLock(coordinator.sessionEvidence, running: true)
        return MenuModel.entries(for: state).compactMap {
            switch $0 {
            case .button(let button): button.title
            case .submenu(let title, _): title
            default: nil
            }
        }
    }

    func lock() {
        session.locked = true
        session.send(.lock)
    }

    func unlock() {
        session.locked = nil
        session.send(.unlock)
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
struct FirstCallLockTests {
    private let line = "Meeting Notes: Lock Mac Once…"

    @Test func aCallOnAMacThatWasNeverLockedGetsNoOfferAndTheMenuSaysWhy() {
        let mac = NewMac()
        defer { mac.clean() }
        #expect(mac.coordinator.sessionEvidence == .needsCalibration)
        #expect(!mac.callIsUp())
        #expect(!mac.menu().contains("Notes for Microsoft Teams?"))
        #expect(mac.menu().contains(line))
    }

    @Test func oneLockAndUnlockDuringTheCallBringsTheOfferAndClearsTheLine() {
        let mac = NewMac()
        defer { mac.clean() }
        #expect(!mac.callIsUp())
        mac.lock()
        #expect(!mac.coordinator.confirmedSession)
        #expect(!mac.callIsUp())
        #expect(!mac.menu().contains(line))
        mac.unlock()
        #expect(mac.callIsUp())
        #expect(mac.menu().contains("Notes for Microsoft Teams?"))
        #expect(!mac.menu().contains(line))
    }

    @Test func theLineStaysAwayWhenNotesAreOffOrCallModeIsOn() {
        let off = NewMac([:])
        defer { off.clean() }
        #expect(!off.menu().contains(line))
        let mac = NewMac()
        defer { mac.clean() }
        #expect(!mac.menu(callMode: true).contains(line))
        #expect(!mac.meetings.needsLock(.unavailable, running: true))
        #expect(!mac.meetings.needsLock(.confirmed, running: true))
        #expect(!mac.meetings.needsLock(.needsCalibration, running: false))
    }

    @Test func theLineComesBackAfterAMacOSUpdateUntilTheNextLock() {
        let store = StandInLockStore()
        let before = NewMac(store: store)
        defer { before.clean() }
        before.lock()
        before.unlock()
        #expect(!before.menu().contains(line))

        let reopened = NewMac(store: store)
        defer { reopened.clean() }
        #expect(!reopened.menu().contains(line))
        #expect(reopened.callIsUp())

        let updated = NewMac(store: store, macOS: "after")
        defer { updated.clean() }
        #expect(updated.menu().contains(line))
        #expect(!updated.callIsUp())
        updated.lock()
        updated.unlock()
        #expect(!updated.menu().contains(line))
        #expect(updated.callIsUp())
    }

    @Test func theMenuNeverShowsTheLineBesideAnotherLineAboutACall() {
        let teams = MeetingEndpoint(app: .teams, pid: 12)
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.meetingNeedsLock = true
        #expect(MenuModel.entries(for: state).contains { "\($0)".contains(line) })
        for meeting in [
            MeetingStatus(offer: MeetingOffer(id: UUID(), endpoint: teams)),
            MeetingStatus(active: teams, episode: UUID()),
            MeetingStatus(notice: .notConfirmed),
        ] {
            state.meeting = meeting
            #expect(!MenuModel.entries(for: state).contains { "\($0)".contains(line) })
        }
    }

    @Test func theLineOpensRecordingSettings() throws {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.meetingNeedsLock = true
        let buttons = MenuModel.entries(for: state).compactMap { entry -> MenuButton? in
            if case .button(let button) = entry { return button }
            return nil
        }
        #expect(try #require(buttons.first { $0.title == line }).action == .settings(.recording))
        state.meeting.previous = MeetingReview(id: UUID(), app: .teams, start: .now, end: .now)
        let menu = NSMenu()
        StatusMenuRenderer { _ in }.populate(menu, state: state)
        #expect(menu.item(withTitle: line)?.isEnabled == true)
        #expect(menu.size.width <= 320)
        state.isAway = true
        #expect(!MenuModel.entries(for: state).contains { "\($0)".contains(line) })
    }
}
