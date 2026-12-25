import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio

struct NamedAppsTests {
    private static let vaultID = "com.example.vault"
    private let call = ListedApp(processID: 10, bundleID: "com.example.call")
    private let music = ListedApp(processID: 20, bundleID: "com.example.music")
    private let vault = ListedApp(processID: 50, bundleID: vaultID)
    private let callLevel: Float = 0.2
    private let vaultLevel: Float = 0.5
    private let musicLevel: Float = 0.1

    private func rig(
        _ listed: [ListedApp],
        running: [ListedApp]? = nil,
        silence: AudioSilence = AudioSilence(bundleIDs: [vaultID]),
        watch: FakeOutputWatch? = FakeOutputWatch([]),
        namesApps: Bool = true,
        ownApp: ListedApp? = nil,
        ancestors: (@Sendable (Int32) -> [Int32])? = nil
    ) async throws -> SystemAudioRig {
        let rig = try SystemAudioRig(
            silence: silence,
            outputWatch: watch,
            alsoRunning: running ?? [vault],
            namesApps: namesApps,
            ownApp: ownApp,
            ancestors: ancestors
        )
        rig.source.setApps(listed)
        try await rig.recorder.start()
        await rig.recorder.apply(RecordingState(callMode: true))
        return rig
    }

    private func pieces(at level: Float, in chunks: [AudioChunk]) -> Int {
        chunks.reduce(0) { total, chunk in
            total + chunk.samples.filter { abs($0 - level) < 0.0001 }.count
        } / (AudioChunk.transcriptionSampleRate / 10)
    }

    private func isClean(_ chunks: [AudioChunk]) -> Bool {
        chunks.allSatisfy { $0.samples.allSatisfy { $0 < vaultLevel - 0.0001 } }
    }

    private static let shared = AudioProcess(
        objectID: 11,
        processID: 70,
        parentProcessID: 1,
        bundleID: "com.apple.WebKit.GPU"
    )
    private static func own(playing: Bool) -> AudioProcess {
        AudioProcess(
            objectID: 9,
            processID: 50,
            bundleID: vaultID,
            isRunningOutput: playing
        )
    }

    @Test(arguments: [[], [NamedAppsTests.shared]])
    func aLeftOutAppWithoutAWindowIsNeverHeardAndCostsNobodyElse(
        _ processes: [AudioProcess]
    ) async throws {
        let rig = try await rig([call], watch: FakeOutputWatch(processes))
        #expect(rig.source.filters == [.naming([call])])
        rig.source.play([10: callLevel, 50: vaultLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        #expect(
            rig.input.statusNote()
                == "com.example.vault is excluded and has no window; "
                + "other apps without a window may not be recorded meanwhile"
        )
        #expect(rig.source.filters == [.naming([call])])
        let chunks = await rig.finish()
        #expect(pieces(at: callLevel, in: chunks) == 30)
        #expect(isClean(chunks))
    }

    @Test func itWorksWithoutAListOfPlayingPrograms() async throws {
        let rig = try await rig([call], watch: nil)
        rig.source.play([10: callLevel, 50: vaultLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        let chunks = await rig.finish()
        #expect(pieces(at: callLevel, in: chunks) == 30)
        #expect(isClean(chunks))
    }

    @Test func aQuietAppMacOSKnowsStillCostsNothing() async throws {
        let rig = try await rig([call], watch: FakeOutputWatch([Self.own(playing: false)]))
        #expect(rig.source.filters == [.leavingOut([])])
        rig.source.play([10: callLevel, 40: musicLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        #expect(rig.source.filters == [.leavingOut([])])
        #expect(pieces(at: callLevel + musicLevel, in: await rig.finish()) == 30)
    }

    @Test func aShortSoundOfALeftOutAppMutesAsBefore() async throws {
        let watch = FakeOutputWatch([Self.own(playing: false)])
        let rig = try await rig([call], watch: watch)
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        rig.clock.set(rig.at(3.5))
        watch.set([Self.own(playing: true)])
        await rig.survey(at: 4)
        await rig.survey(at: 4.3)
        #expect(rig.source.filters.last == .hearingNothing)
        rig.clock.set(rig.at(5))
        watch.set([Self.own(playing: false)])
        await rig.survey(at: 6)
        #expect(rig.source.filters.last == .leavingOut([]))
        #expect(!rig.source.filters.contains { $0.namesApps })
        #expect(pieces(at: callLevel, in: await rig.finish()) == 30)
    }

    @Test func aLeftOutAppThatKeepsPlayingNoLongerMutesTheOthers() async throws {
        let watch = FakeOutputWatch([Self.own(playing: true)])
        let rig = try await rig([call], watch: watch)
        #expect(rig.source.filters == [.hearingNothing])
        await rig.survey(at: 2)
        #expect(rig.source.filters.last == .naming([call]))
        for second in stride(from: 2.0, to: 20, by: 2) {
            rig.source.play([10: callLevel, 50: vaultLevel], seconds: 2, from: rig.at(second))
            await rig.survey(at: second + 2)
        }
        rig.clock.set(rig.at(21))
        watch.set([Self.own(playing: false)])
        await rig.survey(at: 22)
        #expect(rig.source.filters.last == .leavingOut([]))
        let chunks = await rig.finish()
        #expect(pieces(at: callLevel, in: chunks) >= 165)
        #expect(isClean(chunks))
    }

    @Test func soundFromBeforeTheLeftOutAppPlaysIsKept() async throws {
        let watch = FakeOutputWatch([Self.own(playing: false)])
        let rig = try await rig([call], watch: watch)
        rig.source.play([10: callLevel], seconds: 4.2, from: rig.at(0))
        rig.survey.onNextAnswer {
            rig.clock.set(rig.at(4))
            watch.fire(.output(objectID: 99))
            rig.clock.set(rig.at(4.2))
            watch.set([Self.own(playing: true)])
        }
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .hearingNothing)
        await rig.survey(at: 6)
        #expect(rig.source.filters.last == .naming([call]))
        #expect(pieces(at: callLevel, in: await rig.finish()) == 37)
    }

    @Test func aLeftOutAppThatStartsToPlayMutesNobodyWhoIsNamed() async throws {
        let watch = FakeOutputWatch([])
        let rig = try await rig([call], watch: watch)
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        rig.clock.set(rig.at(3))
        watch.set([Self.own(playing: true)])
        rig.source.play([10: callLevel, 50: vaultLevel], seconds: 1, from: rig.at(3))
        await rig.survey(at: 4)
        #expect(rig.source.filters == [.naming([call])])
        #expect(pieces(at: callLevel, in: await rig.finish()) == 40)
    }

    @Test func otherMacOSVersionsMuteAsBefore() async throws {
        let rig = try await rig([call], namesApps: false)
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        #expect(rig.source.filters == [.hearingNothing])
        #expect(await rig.finish().isEmpty)
        let versions = [
            (14, 7, 9, false), (15, 9, 0, false), (26, 0, 0, false), (26, 2, 0, false),
            (26, 5, 9, false), (26, 6, 1, false), (26, 6, 2, true), (26, 7, 0, true),
            (27, 0, 0, false), (27, 2, 1, false), (27, 3, 1, false),
        ]
        for (major, minor, patch, names) in versions {
            let version = OperatingSystemVersion(
                majorVersion: major,
                minorVersion: minor,
                patchVersion: patch
            )
            #expect(SystemAudioInput.canNameApps(on: version) == names)
        }
    }

    @Test(arguments: [false, true], [[], [300]] as [[Int32]])
    func anUnclearLeftOutAppMutesAsBefore(numberListed: Bool, chain: [Int32]) async throws {
        let renamed = ListedApp(processID: 50, bundleID: "com.example.renamed")
        let rig = try await rig(
            numberListed ? [call, renamed] : [call],
            ancestors: { $0 == 50 && !numberListed ? chain : [1] }
        )
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        #expect(rig.source.filters == [.hearingNothing])
        #expect(await rig.finish().isEmpty)
    }

    @Test func aNewAppIsNamedAfterEverythingWasMuted() async throws {
        let rig = try await rig([call])
        rig.survey.set(AudioSilence(bundleIDs: [Self.vaultID], everything: true))
        await rig.survey(at: 2)
        #expect(rig.source.filters.last == .hearingNothing)
        rig.source.setApps([call, music])
        rig.survey.set(AudioSilence(bundleIDs: [Self.vaultID]))
        await rig.survey(at: 4)
        #expect(rig.source.filters.last == .naming([call, music]))
        rig.source.play([20: musicLevel], seconds: 2, from: rig.at(7))
        await rig.survey(at: 10)
        #expect(pieces(at: musicLevel, in: await rig.finish()) == 20)
    }

    @Test func aChangeThatFailsIsTriedAgain() async throws {
        let rig = try await rig([call])
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        rig.source.failUpdates(1)
        rig.source.setApps([call, music])
        await rig.survey(at: 3)
        #expect(rig.source.filters == [.naming([call])])
        await rig.survey(at: 5)
        #expect(rig.source.filters.last == .naming([call, music]))
        rig.source.play([20: musicLevel], seconds: 2, from: rig.at(8))
        await rig.survey(at: 11)
        let chunks = await rig.finish()
        #expect(pieces(at: musicLevel, in: chunks) == 20)
        #expect(pieces(at: callLevel, in: chunks) == 0)
    }

    @Test func recallsOwnSoundIsKnownToBeLeftOutWhileAppsAreNamed() async throws {
        let recall = ListedApp(processID: 41, bundleID: "com.example.recall")
        let named = try await rig([call], ownApp: recall)
        #expect(named.source.filters == [.naming([call])])
        #expect(named.input.lock.withLock { named.input.selfExcludedSince } != nil)
        _ = await named.finish()
        let starter = ListedApp(processID: 60, bundleID: "com.example.starts-recall")
        let started = try await rig(
            [call, starter],
            ownApp: recall,
            ancestors: { $0 == recall.processID ? [60, 1] : [1] }
        )
        #expect(started.source.filters == [.naming([call])])
        _ = await started.finish()
        let muted = try await rig([call], namesApps: false, ownApp: recall)
        #expect(muted.input.lock.withLock { muted.input.selfExcludedSince } == nil)
        _ = await muted.finish()
        let listed = try await rig([call, recall], ownApp: recall)
        #expect(listed.source.filters == [.naming([call])])
        _ = await listed.finish()
    }

    @Test func anAppThatQuitsChangesNothingForTheOthers() async throws {
        let rig = try await rig([call, music])
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        rig.source.setApps([call])
        await rig.survey(at: 3)
        rig.source.play([10: callLevel], seconds: 2, from: rig.at(3))
        rig.source.setApps([call, music])
        await rig.survey(at: 5)
        #expect(rig.source.filters == [.naming([call, music])])
        #expect(pieces(at: callLevel, in: await rig.finish()) == 50)
    }

    @Test func anAppThatOpensIsNamedAndOnlySoundAroundTheChangeIsLost() async throws {
        let rig = try await rig([call])
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        rig.source.setApps([call, music])
        await rig.survey(at: 3)
        #expect(rig.source.filters == [.naming([call]), .naming([call, music])])
        rig.source.play([10: vaultLevel], seconds: 1, from: rig.at(3))
        rig.source.play([10: callLevel, 20: musicLevel], seconds: 3, from: rig.at(4.1))
        await rig.survey(at: 8)
        let chunks = await rig.finish()
        #expect(pieces(at: callLevel, in: chunks) == 27)
        #expect(pieces(at: callLevel + musicLevel, in: chunks) == 30)
        #expect(isClean(chunks))
    }

    @Test func anAppThatQuitWhileAnotherOpensCostsNoWaitingSound() async throws {
        let other = ListedApp(processID: 21, bundleID: "com.example.other")
        let rig = try await rig([call, music])
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        rig.source.setApps([call, other])
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .naming([call, other]))
        #expect(pieces(at: callLevel, in: await rig.finish()) == 27)
    }

    @Test(arguments: [false, true])
    func aLeftOutAppThatLosesItsWindowIsNotHeard(comesBack: Bool) async throws {
        let rig = try await rig([call, vault], running: [vault])
        #expect(rig.source.filters == [.leavingOut([50])])
        rig.source.setApps([call])
        rig.source.play([10: vaultLevel], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .naming([call]))
        if comesBack {
            rig.source.setApps([call, vault])
            rig.source.play([10: vaultLevel], seconds: 1, from: rig.at(3))
            await rig.survey(at: 4)
            #expect(rig.source.filters.last == .leavingOut([50]))
            rig.source.play([10: vaultLevel], seconds: 1, from: rig.at(4))
        }
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(6))
        await rig.survey(at: 10)
        let chunks = await rig.finish()
        #expect(isClean(chunks))
        #expect(pieces(at: callLevel, in: chunks) == 30)
    }

    @Test(arguments: [false, true])
    func aNamedAppThatIsLeftOutTakesTheWaitingSoundWithIt(vaultOpens: Bool) async throws {
        let rig = try await rig([call, music])
        rig.source.play([20: vaultLevel], seconds: 3, from: rig.at(0))
        rig.survey.set(AudioSilence(bundleIDs: [Self.vaultID, music.bundleID]))
        if vaultOpens { rig.source.setApps([call, music, vault]) }
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == (vaultOpens ? .leavingOut([20, 50]) : .naming([call])))
        #expect(await rig.finish().isEmpty)
    }

    @Test(arguments: [false, true])
    func aNamedAppThatIsLeftOutAfterItsWindowClosedTakesItsSoundWithIt(
        anotherOpens: Bool
    ) async throws {
        let rig = try await rig([call, music])
        rig.source.play([20: vaultLevel], seconds: 3, from: rig.at(0))
        rig.survey.set(AudioSilence(bundleIDs: [Self.vaultID, music.bundleID]))
        let other = ListedApp(processID: 21, bundleID: "com.example.other")
        let left = anotherOpens ? [call, other] : [call]
        rig.source.setApps(left)
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .naming(Set(left)))
        #expect(await rig.finish().isEmpty)
    }

    @Test(arguments: [[60: [70, 1]], [70: [60, 1]]] as [[Int32: [Int32]]])
    func aNamedAppWithoutAWindowIsDroppedOnceItBelongsToALeftOutOne(
        chains: [Int32: [Int32]]
    ) async throws {
        let related = ListedApp(processID: 60, bundleID: "com.example.related")
        let other = ListedApp(processID: 70, bundleID: "com.example.other")
        let rig = try await rig(
            [call, related],
            running: [vault, other, related],
            ancestors: { chains[$0] ?? [1] }
        )
        #expect(rig.source.filters == [.naming([call, related])])
        rig.source.setApps([call])
        rig.source.play([60: vaultLevel], seconds: 3, from: rig.at(0))
        rig.survey.set(AudioSilence(bundleIDs: [Self.vaultID, other.bundleID]))
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .naming([call]))
        #expect(await rig.finish().isEmpty)
    }

    @Test func whatADroppedAppPlayedDuringTheCheckIsNotKept() async throws {
        let other = ListedApp(processID: 21, bundleID: "com.example.other")
        let rig = try await rig([call, music], running: [vault, music])
        rig.source.setApps([call, other])
        rig.survey.onNextAnswer { [music, vaultLevel] in
            rig.source.play([music.processID: vaultLevel], seconds: 2, from: rig.at(3))
            rig.clock.set(rig.at(5.5))
        }
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .naming([call, other]))
        rig.survey.set(AudioSilence(bundleIDs: [Self.vaultID, music.bundleID]))
        await rig.survey(at: 10)
        #expect(await rig.finish().isEmpty)
    }

    @Test func aLeftOutAppWithAWindowButAnUnclearStartMutesAsBefore() async throws {
        let rig = try await rig(
            [call, music],
            silence: AudioSilence(bundleIDs: [Self.vaultID, music.bundleID]),
            ancestors: { $0 == 20 ? [300] : [1] }
        )
        #expect(rig.source.filters == [.hearingNothing])
        _ = await rig.finish()
    }

    @Test func aNamedAppThatIsQuittingCostsNothing() async throws {
        let hasQuit = OSAllocatedUnfairLock(initialState: false)
        let rig = try await rig(
            [call, music],
            ancestors: { $0 == 20 && hasQuit.withLock { $0 } ? [] : [1] }
        )
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        hasQuit.withLock { $0 = true }
        await rig.survey(at: 3)
        #expect(rig.source.filters == [.naming([call, music])])
        #expect(pieces(at: callLevel, in: await rig.finish()) == 30)
    }

    @Test func whatIsUnclearIsNotNamed() async throws {
        let listed = [
            call, music,
            ListedApp(processID: 60, bundleID: ""),
            ListedApp(processID: 61, bundleID: "com.example.vault.helper"),
            ListedApp(processID: 62, bundleID: "com.example.first"),
            ListedApp(processID: 62, bundleID: "com.example.second"),
            ListedApp(processID: 63, bundleID: "com.example.started-by-vault"),
            ListedApp(processID: 64, bundleID: "com.example.starts-vault"),
            ListedApp(processID: 65, bundleID: "com.example.gone"),
            ListedApp(processID: 66, bundleID: "com.example.started-by-music"),
            ListedApp(processID: 67, bundleID: "com.example.half-read"),
        ]
        let chains: [Int32: [Int32]] = [
            50: [64, 1], 63: [49, 50, 1], 65: [], 66: [20, 1], 67: [300],
        ]
        let rig = try await rig(
            listed,
            silence: AudioSilence(bundleIDs: [Self.vaultID, music.bundleID]),
            ancestors: { chains[$0] ?? [1] }
        )
        #expect(rig.source.filters == [.naming([call])])
        _ = await rig.finish()
    }

    @Test(arguments: [vaultID + ".helper", "com.example.other"])
    func aProcessNumberUsedAgainIsNotStillNamed(by bundleID: String) async throws {
        let rig = try await rig([call, music])
        rig.source.play([10: callLevel], seconds: 3, from: rig.at(0))
        let next = ListedApp(processID: 20, bundleID: bundleID)
        rig.source.setApps([call, next])
        await rig.survey(at: 3)
        let isAllowed = bundleID == "com.example.other"
        #expect(rig.source.filters.last == .naming(isAllowed ? [call, next] : [call]))
        #expect(await rig.finish().isEmpty)
    }

    @Test func aBrowserInDoubtStillMutesWhileItPlays() async throws {
        let chrome = PlaybackSilence(
            processID: 30,
            bundleID: "com.google.Chrome",
            name: "Google Chrome",
            situation: "has a private window",
            fallback: "a private window"
        )
        func helper(on: Bool) -> AudioProcess {
            AudioProcess(
                objectID: 7,
                processID: 31,
                parentProcessID: 30,
                bundleID: "com.google.Chrome.helper",
                isRunningOutput: on
            )
        }
        let watch = FakeOutputWatch([helper(on: true)])
        let rig = try await rig(
            [call],
            silence: AudioSilence(bundleIDs: [Self.vaultID], whilePlaying: [chrome]),
            watch: watch
        )
        #expect(rig.source.filters == [.hearingNothing])
        #expect(rig.input.statusNote()?.hasPrefix("silenced: Google Chrome is playing") == true)
        watch.set([helper(on: false)])
        await rig.survey(at: 3)
        #expect(rig.source.filters.last == .naming([call]))
        _ = await rig.finish()
    }

    @Test func onlyAStrictFilterCountsAsLeavingOutMore() {
        let one = SystemAudioFilter.naming([call])
        let two = SystemAudioFilter.naming([call, music])
        #expect(one.leavesOutMore(than: .leavingOut([])))
        #expect(SystemAudioFilter.hearingNothing.leavesOutMore(than: one))
        #expect(!SystemAudioFilter.leavingOut([50]).leavesOutMore(than: one))
        #expect(!one.leavesOutMore(than: .hearingNothing))
        #expect(!one.leavesOutMore(than: two))
        #expect(SystemAudioFilter.only(call).leavesOutMore(than: one))
        #expect(one.leavesOutMore(than: .only(call)))
    }
}
