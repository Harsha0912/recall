import FluidAudio
import Foundation
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio

private struct LoadFailed: Error, LocalizedError {
    var errorDescription: String? { "short of memory" }
}

private let offline = URLError(.notConnectedToInternet)
private let notLoaded = TranscriptionError.modelNotLoaded(model: "test", reason: "short of memory")
private let unreachable = TranscriptionError.modelUnreachable(
    model: "test",
    reason: offline.localizedDescription
)

private final class ModelOnDisk: Sendable {
    struct State {
        var isHere = true
        var loads = 0
        var downloads = 0
        var repairs = 0
        var tidied = 0
        var loadFailure: (any Error)?
        var downloadFailure: (any Error)?
        var repairFailure: (any Error)?
        var isFixedByRepair = false
        var time = ContinuousClock.now
        var isHeld = false
        var failsOnce = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var now: State { state.withLockUnchecked { $0 } }

    func set(_ change: (inout State) -> Void) { state.withLockUnchecked { change(&$0) } }

    func holder(_ repairs: ModelHolder<Int>.Repairs = .afterThreeFailures) -> ModelHolder<Int> {
        ModelHolder(
            name: "test",
            files: ModelHolder<Int>.Files(
                areHere: { self.now.isHere },
                download: {
                    self.set { $0.downloads += 1 }
                    if let failure = self.now.downloadFailure { throw failure }
                    self.set { $0.isHere = true }
                },
                load: {
                    self.set { $0.loads += 1 }
                    try await waitUntil("the load may go on") { !self.now.isHeld }
                    if let failure = self.now.loadFailure { throw failure }
                    if self.now.failsOnce, self.now.loads == 1 { throw LoadFailed() }
                    return self.now.loads
                },
                repair: {
                    self.set { $0.repairs += 1 }
                    if let failure = self.now.repairFailure { throw failure }
                    self.set { if $0.isFixedByRepair { $0.loadFailure = nil } }
                },
                tidy: { self.set { $0.tidied += 1 } }
            ),
            repairs: repairs,
            retryDelay: .seconds(60),
            now: { self.now.time }
        )
    }

    func aMinutePasses() { set { $0.time += .seconds(60) } }
}

extension ModelHolder {
    fileprivate func startCalls(_ count: Int) -> [Task<Model, any Error>] {
        (0..<count).map { _ in Task { try await self.loaded() } }
    }

    fileprivate func afterThem() {}
}

@Suite(.timeLimit(.minutes(5))) struct ModelHolderTests {
    private let disk = ModelOnDisk()

    private func fail(_ holder: ModelHolder<Int>, times: Int, with error: TranscriptionError)
        async
    {
        for _ in 0..<times {
            await #expect(throws: error) { try await holder.loaded() }
            disk.aMinutePasses()
        }
    }

    @Test func aModelOnThisMacIsLoadedOnceAndNeverDownloaded() async throws {
        let holder = disk.holder()
        #expect(try await holder.loaded() == 1)
        #expect(try await holder.loaded() == 1)
        #expect(disk.now.downloads == 0)
        #expect(disk.now.repairs == 0)
    }

    @Test func aMissingModelIsDownloadedFirst() async throws {
        disk.set { $0.isHere = false }
        #expect(try await disk.holder().loaded() == 1)
        #expect(disk.now.downloads == 1)
        #expect(disk.now.repairs == 0)
    }

    @Test func aMissingModelThatCannotBeDownloadedSaysWhy() async throws {
        disk.set {
            $0.isHere = false
            $0.downloadFailure = offline
        }
        let holder = disk.holder()
        await fail(holder, times: 4, with: unreachable)
        disk.set { $0.downloadFailure = LoadFailed() }
        await fail(
            holder,
            times: 4,
            with: .modelUnavailable(model: "test", reason: "short of memory")
        )
        #expect(disk.now.loads == 0)
        #expect(disk.now.repairs == 0)
        disk.set { $0.downloadFailure = nil }
        #expect(try await holder.loaded() == 1)
    }

    @Test func twoFailedLoadsLeaveTheFilesAloneAndTheThirdTryLoads() async throws {
        disk.set { $0.loadFailure = LoadFailed() }
        let holder = disk.holder()
        await fail(holder, times: 2, with: notLoaded)
        disk.set { $0.loadFailure = nil }
        #expect(try await holder.loaded() == 3)
        #expect(disk.now.downloads == 0)
        #expect(disk.now.repairs == 0)
    }

    @Test func aFailedLoadIsNotTriedAgainWithinAMinute() async throws {
        disk.set { $0.loadFailure = LoadFailed() }
        let holder = disk.holder()
        await #expect(throws: notLoaded) { try await holder.loaded() }
        disk.set { $0.time += .seconds(59) }
        await #expect(throws: notLoaded) { try await holder.loaded() }
        #expect(disk.now.loads == 1)
        disk.set { $0.time += .seconds(1) }
        await #expect(throws: notLoaded) { try await holder.loaded() }
        #expect(disk.now.loads == 2)
    }

    @Test func aModelThatFailsThreeTimesIsRepairedOnce() async throws {
        disk.set {
            $0.loadFailure = LoadFailed()
            $0.isFixedByRepair = true
        }
        let holder = disk.holder()
        await fail(holder, times: 2, with: notLoaded)
        #expect(disk.now.repairs == 0)
        #expect(disk.now.tidied == 0)
        #expect(try await holder.loaded() == 4)
        #expect(disk.now.repairs == 1)
        #expect(disk.now.downloads == 0)
        #expect(disk.now.tidied == 1)
    }

    @Test func aCommandLoadsTwiceBeforeItRepairs() async throws {
        disk.set {
            $0.loadFailure = LoadFailed()
            $0.isFixedByRepair = true
        }
        #expect(try await disk.holder(.atOnce).loaded() == 3)
        #expect(disk.now.repairs == 1)
    }

    @Test func aCommandLeavesAModelAloneThatLoadsTheSecondTime() async throws {
        disk.set { $0.failsOnce = true }
        #expect(try await disk.holder(.atOnce).loaded() == 2)
        #expect(disk.now.repairs == 0)
    }

    @Test(arguments: [ModelHolder<Int>.Repairs.afterThreeFailures, .atOnce])
    func aNewCopyThatDoesNotLoadEitherIsTheLastOne(repairs: ModelHolder<Int>.Repairs)
        async throws
    {
        disk.set { $0.loadFailure = LoadFailed() }
        let holder = disk.holder(repairs)
        await fail(holder, times: 10, with: notLoaded)
        #expect(disk.now.repairs == 1)
        disk.set { $0.loadFailure = nil }
        _ = try await holder.loaded()
        #expect(disk.now.repairs == 1)
    }

    @Test func aRepairWithoutInternetIsTriedAgainAndTheOldCopyStillLoads() async throws {
        disk.set {
            $0.loadFailure = LoadFailed()
            $0.repairFailure = offline
        }
        let holder = disk.holder()
        await fail(holder, times: 2, with: notLoaded)
        let reason = "short of memory\nNo new copy yet: \(offline.localizedDescription)"
        await fail(holder, times: 3, with: .modelUnreachable(model: "test", reason: reason))
        #expect(disk.now.repairs == 3)
        disk.set { $0.loadFailure = nil }
        #expect(try await holder.loaded() == 6)
        #expect(disk.now.downloads == 0)
    }

    @Test func aRepairThatFailedForAnyOtherReasonIsTriedAgainToo() async throws {
        disk.set {
            $0.loadFailure = LoadFailed()
            $0.repairFailure = ModelRepair.Trouble.noRoom
            $0.isFixedByRepair = true
        }
        let holder = disk.holder()
        await fail(holder, times: 2, with: notLoaded)
        let noRoom = TranscriptionError.modelNotLoaded(
            model: "test",
            reason: "short of memory\nNo new copy yet: It needs 2 GB of free space."
        )
        await fail(holder, times: 4, with: noRoom)
        #expect(disk.now.repairs == 4)
        disk.set { $0.repairFailure = nil }
        #expect(try await holder.loaded() == 8)
    }

    @Test func aReasonNeverNamesTheHomeFolder() async throws {
        disk.set {
            $0.loadFailure = AsrModelsError.modelNotFound(
                "part",
                URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("models")
            )
        }
        let error = await #expect(throws: TranscriptionError.self) {
            try await disk.holder().loaded()
        }
        let said = try #require(error?.localizedDescription)
        #expect(!said.contains(NSHomeDirectory()))
        #expect(said.contains("~/models"))
    }

    @Test func everyoneWhoWaitsSharesOneLoad() async throws {
        disk.set { $0.isHeld = true }
        let holder = disk.holder()
        let waiting = await holder.startCalls(4)
        await holder.afterThem()
        disk.set { $0.isHeld = false }
        for one in waiting { #expect(try await one.value == 1) }
        #expect(disk.now.loads == 1)
    }

    @Test func everyoneWhoWaitsHearsOfOneFailure() async throws {
        disk.set {
            $0.isHeld = true
            $0.loadFailure = LoadFailed()
        }
        let holder = disk.holder()
        let waiting = await holder.startCalls(4)
        await holder.afterThem()
        disk.set { $0.isHeld = false }
        for one in waiting { await #expect(throws: notLoaded) { try await one.value } }
        #expect(disk.now.loads == 1)
        disk.aMinutePasses()
        await fail(holder, times: 1, with: notLoaded)
        #expect(disk.now.loads == 2)
        #expect(disk.now.repairs == 0)
    }
}

private final class DamagedModel: Sendable {
    let folder: URL
    let holder: ModelHolder<AsrManager>
    let downloads = OSAllocatedUnfairLock(initialState: 0)

    init(_ model: ParakeetEngine.Model) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("damaged-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(
                AsrModels.defaultCacheDirectory(for: model.version).lastPathComponent,
                isDirectory: true
            )
        let files = ParakeetEngine.files(
            of: model,
            in: folder,
            fetch: { [downloads] _ in downloads.withLock { $0 += 1 } }
        )
        let time = ContinuousClock.now
        holder = ModelHolder(
            name: model.name,
            files: files,
            repairs: .afterThreeFailures,
            retryDelay: .seconds(60),
            now: { time }
        )
        #expect(!files.areHere())
        for part in model.parts where part.hasSuffix(".mlmodelc") {
            try write(Data("damaged \(part)".utf8), to: "\(part)/coremldata.bin")
        }
        let words = (0..<model.version.blankId).map { ("\($0)", "a") }
        let vocabulary = Dictionary(uniqueKeysWithValues: words)
        try write(
            try JSONSerialization.data(withJSONObject: vocabulary),
            to: try #require(model.parts.first { $0.hasSuffix(".json") })
        )
        #expect(files.areHere())
    }

    deinit { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    func write(_ data: Data, to name: String) throws {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: file)
    }

    func contents() throws -> [String: Data] {
        var found: [String: Data] = [:]
        for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appendingPathComponent(name)
            if let data = try? Data(contentsOf: file) { found[name] = data }
        }
        return found
    }

    func failsToLoad() async -> Bool {
        do {
            _ = try await holder.loaded()
            return false
        } catch TranscriptionError.modelNotLoaded {
            return true
        } catch {
            Issue.record("said \(error)")
            return false
        }
    }
}

@Suite(.timeLimit(.minutes(5))) struct DamagedSpeechModelTests {
    @Test(arguments: [ParakeetEngine.Model.english, .multilingual])
    func aDamagedModelStaysOnDiskWhenItDoesNotLoad(model: ParakeetEngine.Model) async throws {
        let damaged = try DamagedModel(model)
        let before = try damaged.contents()
        #expect(before.count == 5)
        #expect(await damaged.failsToLoad())
        #expect(try damaged.contents() == before)
        #expect(damaged.downloads.withLock { $0 } == 0)
    }

    @Test(arguments: [ParakeetEngine.Model.english, .multilingual])
    func aLeftoverPieceOfADownloadDoesNotStopTheModelFromLoading(model: ParakeetEngine.Model)
        async throws
    {
        let damaged = try DamagedModel(model)
        try damaged.write(Data(), to: "Encoder.mlmodelc/weights/weight.bin.partial")
        #expect(await damaged.failsToLoad())
        #expect(damaged.downloads.withLock { $0 } == 1)
    }

    @Test(arguments: [ParakeetEngine.Model.english, .multilingual])
    func theLibraryStillKeepsTheModelWhereRecallLooks(model: ParakeetEngine.Model) {
        let folder = AsrModels.defaultCacheDirectory(for: model.version)
        #expect(model.repository.folderName == folder.lastPathComponent)
        #expect(model.repository.revision == "main")
        #expect(model.repository.subPath == nil)
        #expect(model.parts.count == 5)
    }
}
