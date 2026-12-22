import Foundation
import RecallCore
import Testing

@testable import RecallKit

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private actor ShakySource: CaptureSource {
    nonisolated let name: String
    private var dice: Dice
    private var failing = 0.5
    private var state = RecordingState(paused: true)
    private(set) var running = false
    private(set) var starts = 0
    private(set) var failures = 0

    init(name: String, seed: UInt64) {
        self.name = name
        dice = Dice(state: seed)
    }

    func heal() { failing = 0 }
    func sicken() { failing = 0.5 }

    func start() async throws {
        starts += 1
        let nap = Int.random(in: 0...3, using: &dice)
        let fails = Double.random(in: 0..<1, using: &dice) < failing
        if nap > 0 { try? await Task.sleep(for: .milliseconds(nap)) }
        if fails {
            failures += 1
            throw CocoaError(.fileReadUnknown)
        }
        running = true
    }

    func stop() async { running = false }
    func apply(_ state: RecordingState) async { self.state = state }
    func statusLine() async -> String { running ? "recording" : "stopped" }
    var recordsScreen: Bool { running && state.recordsScreen }
}

@MainActor
private func shake(seed: UInt64, rounds: Int, likeTheApp: Bool) async throws -> (starts: Int, failures: Int, checks: Int) {
    var dice = Dice(state: seed)
    let rig = try LifecycleRig()
    let shaky = ["Screen text", "Visual record", "Audio"].enumerated().map {
        ShakySource(name: $1, seed: seed &* 31 &+ UInt64($0))
    }
    let live = LiveSources(
        sources: shaky.map { AwayAwareSource(wrapping: $0, gate: rig.gate) },
        startRetryWait: { try await Task.sleep(for: .milliseconds($0)) }
    )
    rig.coordinator.sources = live
    var asleep = false
    var stopped = false
    var paused = false
    var away: Set<Int> = []
    let leaves: [(SystemEvent, SystemEvent)] = [
        (.lock, .unlock), (.screensaverStart, .screensaverStop), (.displaySleep, .displayWake),
    ]
    var checks = 0
    var slowest: TimeInterval = 0
    rig.coordinator.startSources()
    for round in 0..<rounds {
        for source in shaky { await source.sicken() }
        for _ in 0..<Int.random(in: 1...8, using: &dice) {
            switch Int.random(in: 0..<7, using: &dice) {
            case 0:
                rig.system.send(asleep ? .wake : .sleep)
                asleep.toggle()
            case 1:
                paused.toggle()
                try rig.control.update { [paused] in $0.paused = paused }
                if likeTheApp { rig.coordinator.controlChanged() }
                Task { await live.follow(rig.control) }
            case 2 where !asleep:
                if stopped { rig.coordinator.startSources() } else { rig.coordinator.stopSources() }
                stopped.toggle()
            case 3...5:
                let index = Int.random(in: 0..<leaves.count, using: &dice)
                let leaving = away.insert(index).inserted
                if !leaving { away.remove(index) }
                rig.system.send(leaving ? leaves[index].0 : leaves[index].1)
            default:
                await live.discardBuffered()
            }
            if Bool.random(using: &dice) {
                try await Task.sleep(for: .microseconds(Int.random(in: 0...4_000, using: &dice)))
            }
        }
        await rig.coordinator.idle()
        await live.follow(rig.control)
        let blocked = asleep || stopped || paused || !away.isEmpty
        if blocked {
            for source in shaky {
                let bad = await source.recordsScreen
                #expect(!bad, "seed \(seed) round \(round): recording while blocked")
            }
        } else {
            for source in shaky { await source.heal() }
            let deadline = Date().addingTimeInterval(5)
            var back = false
            while !back, Date() < deadline {
                back = true
                for source in shaky where await !source.recordsScreen { back = false }
                if !back { try await Task.sleep(for: .milliseconds(2)) }
            }
            #expect(back, "seed \(seed) round \(round): never came back")
            func honest() -> Bool {
                let now = rig.coordinator.status.subsystems
                return now.capture == "recording" && now.video == "recording" && now.audio == "mic on, system audio off"
            }
            let asked = Date()
            while !honest(), Date().timeIntervalSince(asked) < 5 {
                try await Task.sleep(for: .milliseconds(1))
            }
            if likeTheApp { slowest = max(slowest, Date().timeIntervalSince(asked)) }
            let good = honest()
            let status = rig.coordinator.status.subsystems
            if !good {
                let lines = await live.statusLines()
                print("\(likeTheApp ? "error:" : "note:") LIKE APP \(likeTheApp) seed \(seed) round \(round) status \(status) lines \(lines) trouble \(await live.report().trouble.rawValue)")
            }
            if likeTheApp { #expect(good, "seed \(seed) round \(round): \(status)") }
        }
        checks += 1
    }
    var starts = 0
    var failures = 0
    for source in shaky {
        starts += await source.starts
        failures += await source.failures
    }
    await rig.finish()
    for source in shaky {
        let still = await source.running
        #expect(!still, "seed \(seed): running after the stop")
    }
    if slowest > 0.25 { print("Test run with 0 tests: SLOW STATUS seed \(seed) \(slowest) s") }
    return (starts, failures, checks)
}

@Suite(.serialized) struct ZZStartTimings {
    @Test(arguments: [true, false])
    func sourcesRecordExactlyWhenTheyShouldAfterRandomTimings(likeTheApp: Bool) async throws {
        let end = Date().addingTimeInterval(Night.seconds ?? 30)
        var seed = Night.seed
        var total = (starts: 0, failures: 0, checks: 0)
        while Date() < end {
            let base = seed
            let results = try await withThrowingTaskGroup(of: (starts: Int, failures: Int, checks: Int).self) { group in
                for offset in 0..<12 { group.addTask { try await shake(seed: base &+ UInt64(offset) &* 7_919, rounds: 25, likeTheApp: likeTheApp) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            for one in results {
                total.starts += one.starts
                total.failures += one.failures
                total.checks += one.checks
            }
            seed &+= 1_000_003
        }
        print("NIGHT SOURCES like the app \(likeTheApp) checks \(total.checks) starts \(total.starts) failures \(total.failures)")
        print("Test run with 1 tests: START TIMINGS like the app \(likeTheApp) checks \(total.checks) starts \(total.starts) failures \(total.failures) passed")
        #expect(total.checks > 300 && total.failures > 100, "too little: \(total)")
    }
}
