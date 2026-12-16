import CryptoKit
import Darwin
import Foundation
@testable import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

struct TrialUpdateSessionTests {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)
    private let installed = String(repeating: "1", count: 40)
    private let candidate = String(repeating: "2", count: 40)
    private let files = FileManager.default

    private func withOffer(
        _ run: (URL, UpdateActivation, UpdateActivation.Offer, AppBuildStamp) throws -> Void
    ) throws {
        let directory = try UpdateProbeFixture.root(id: UUID())
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let key = SymmetricKey(size: .bits256)
        let host = UpdateActivation(directory: directory, key: key, installed: installed)
        let offer = try host.offer(
            candidate: candidate,
            nextDaily: now.addingTimeInterval(40),
            at: now,
            expires: now.addingTimeInterval(120)
        )
        let path = directory.appendingPathComponent("update-session/trial-key")
        try #require(
            files.createFile(
                atPath: path.path,
                contents: key.withUnsafeBytes { Data($0) },
                attributes: [.posixPermissions: 0o600]
            )
        )
        let stamp = try #require(AppBuildStamp(revision: nil, verificationRevision: installed))
        try run(directory, host, offer, stamp)
    }

    @Test(arguments: [true, false])
    func onlyAReadySessionCanSubmitOneRequest(manual: Bool) throws {
        try withOffer { directory, host, offer, stamp in
            let session = try #require(TrialUpdateSession.connect(in: directory, stamp: stamp))
            #expect(TrialUpdateSession.connect(in: directory, stamp: stamp) == nil)
            var state = MenuState()
            state.isDatabaseOpen = true
            state.lastTick = .recording
            state.buildStamp = stamp
            state.updates = try session.check(
                at: now,
                manual: nil,
                state: state,
                idle: true,
                available: true
            )
            #expect(state.updates?.id == offer.id)
            #expect(state.updates?.isChecking == false)
            let time = now.addingTimeInterval(manual ? 5 : 40)
            let id = manual ? offer.id : nil
            func check(_ active: Bool = true) throws -> UpdateMenuState? {
                try session.check(
                    at: time,
                    manual: id,
                    state: state,
                    idle: !manual,
                    available: active
                )
            }
            state.backupRemovalPending = true
            #expect(try check()?.status == .uncertain)
            #expect(try check()?.isChecking == false)
            state.backupRemovalPending = false
            state.control.callMode = true
            #expect(try check()?.isChecking == false)
            state.control.callMode = false
            state.control.paused = true
            #expect(try check()?.isChecking == false)
            state.control.paused = false
            #expect(try check(false)?.isChecking == false)
            let stale = try session.check(
                at: time,
                manual: manual ? UUID() : nil,
                state: state,
                idle: false,
                available: true
            )
            #expect(stale?.isChecking == false)
            #expect(throws: (any Error).self) {
                try session.check(
                    at: time,
                    manual: id,
                    state: state,
                    idle: !manual,
                    available: true,
                    authorize: { _ in false }
                )
            }
            #expect(try host.take(expected: offer.id, at: time) == nil)
            #expect(try check()?.isChecking == true)
            #expect(try check()?.isChecking == true)
            #expect(try host.take(expected: offer.id, at: time) == (manual ? .manual : .daily))
            #expect(try host.take(expected: offer.id, at: time) == nil)
            #expect(try check() == nil)
        }
    }

    @Test func replacementCannotReceiveAnOlderClick() throws {
        try withOffer { directory, host, offer, stamp in
            let session = try #require(TrialUpdateSession.connect(in: directory, stamp: stamp))
            var state = MenuState()
            state.isDatabaseOpen = true
            state.lastTick = .recording
            state.buildStamp = stamp
            state.updates = try session.check(
                at: now,
                manual: nil,
                state: state,
                idle: false,
                available: true
            )
            let other = try host.offer(
                candidate: String(repeating: "3", count: 40),
                nextDaily: now,
                at: now,
                expires: now.addingTimeInterval(120)
            )
            let result = try session.check(
                at: now,
                manual: offer.id,
                state: state,
                idle: true,
                available: true
            )
            #expect(result?.id == other.id && result?.isChecking == false)
            #expect(try host.take(expected: other.id, at: now) == nil)
        }
    }

    @Test(arguments: ["release", "symlink", "links", "overlong", "shared"])
    func refusesUnsafeKeyMaterial(_ test: String) throws {
        try withOffer { directory, _, _, stamp in
            let path = directory.appendingPathComponent("update-session/trial-key")
            let other = directory.appendingPathComponent("other")
            var build = stamp
            switch test {
            case "release":
                build = try #require(AppBuildStamp(revision: installed, verificationRevision: nil))
            case "symlink":
                try files.moveItem(at: path, to: other)
                try files.createSymbolicLink(at: path, withDestinationURL: other)
            case "links": try files.linkItem(at: path, to: other)
            case "overlong": try Data(repeating: 1, count: 33).write(to: path)
            default: try #require(chmod(path.path, 0o644) == 0)
            }
            #expect(TrialUpdateSession.connect(in: directory, stamp: build) == nil)
            #expect(files.fileExists(atPath: path.path))
        }
    }
}
