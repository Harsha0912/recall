import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var isOpen = true

    var isWaiting: Bool { lock.withLock { waiting != nil } }

    func close() { lock.withLock { isOpen = false } }

    func answer() async -> AudioSilence {
        await withCheckedContinuation { continuation in
            let passes = lock.withLock {
                if !isOpen { waiting = continuation }
                return isOpen
            }
            if passes { continuation.resume() }
        }
        return AudioSilence(bundleIDs: [])
    }

    func release() {
        let released = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        released?.resume()
    }
}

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

private struct Report: Error, CustomStringConvertible {
    let description: String
}

private struct Loss {
    var perEvent: [Double] = []
    var quietLoss = 0.0
}

struct WindowLossMeasurement {
    private func run(check: Int, buffer: Int, events count: Int, seed: UInt64) async throws -> Loss {
        let app = ListedApp(processID: 10, bundleID: "com.example.meeting")
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let gate = Gate()
        let windows = FakeWindowEvents()
        let never = TestTimer()
        let source = FakeSystemAudioSource(apps: [app], heard: { clock.heard(at: $0) })
        let input = SystemAudioInput(
            silencedApps: { await gate.answer() },
            source: source,
            windowEvents: windows,
            runningApps: { [app] },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { _ in await never.wait() }),
            ledger: AudioHoldLedger(write: { _ in })
        )
        input.meeting.useManual(false)
        #expect(input.meeting.renew(app))
        let released = OSAllocatedUnfairLock(initialState: 0)
        try await input.start(
            generation: input.meeting.generation,
            onSamples: { piece in released.withLock { $0 += piece.samples.count } },
            onStop: { reason in Issue.record("stopped: \(reason)") }
        )
        gate.close()
        var dice = Dice(state: seed)
        let spacing = 6000
        var events = (0..<count).map { 5000 + $0 * spacing + Int.random(in: 0..<3000, using: &dice) }
        let end = 5000 + count * spacing
        let sound = [Float](repeating: 0.2, count: 16 * buffer)
        var now = 0
        var nextCheck = 2000
        var ends = Int.max
        var task: Task<Void, Never>?
        var nextBuffer = buffer
        var loss = Loss()
        var pushed = 0
        var lostBefore = 0.0

        func lost() -> Double {
            Double(pushed - released.withLock { $0 }) / 16_000 - input.heldSeconds
        }
        func begin() async {
            guard task == nil else {
                await input.refreshFilter()
                return
            }
            task = Task { await input.refreshFilter() }
            while !gate.isWaiting { await Task.yield() }
            ends = now + check
        }
        func finish() async {
            let done = OSAllocatedUnfairLock(initialState: false)
            let running = task
            Task {
                await running?.value
                done.withLock { $0 = true }
            }
            gate.release()
            while !gate.isWaiting, !done.withLock({ $0 }) { await Task.yield() }
            if gate.isWaiting {
                ends = now + check
            } else {
                task = nil
                ends = .max
                nextCheck = now + 2000
            }
        }
        while now < end {
            let event = events.first ?? .max
            now = min(event, min(nextBuffer, min(ends, task == nil ? nextCheck : .max)))
            clock.set(clock.wall(at: Double(now) / 1000))
            if now % 1000 < buffer { _ = input.meeting.renew(app, continuing: true) }
            if now == nextBuffer {
                source.push(
                    sound,
                    startingAt: clock.wall(at: Double(now - buffer) / 1000)
                )
                pushed += sound.count
                nextBuffer += buffer
            }
            if now == ends { await finish() }
            if now == event {
                let before = lost()
                if loss.perEvent.isEmpty { loss.quietLoss = before } else {
                    loss.perEvent[loss.perEvent.count - 1] = before - lostBefore
                }
                lostBefore = before
                loss.perEvent.append(0)
                events.removeFirst()
                windows.fire()
                await begin()
            } else if task == nil, now == nextCheck {
                await begin()
            }
        }
        loss.perEvent[loss.perEvent.count - 1] = lost() - lostBefore
        while task != nil { await finish() }
        await input.stop()
        return loss
    }

    @Test(arguments: [40, 120, 300, 1000], [20, 100])
    func measure(check: Int, buffer: Int) async throws {
        let loss = try await run(check: check, buffer: buffer, events: 300, seed: 7)
        let sorted = loss.perEvent.sorted()
        let mean = sorted.reduce(0, +) / Double(sorted.count)
        func ms(_ value: Double) -> Int { Int((value * 1000).rounded()) }
        var dice = Dice(state: 11)
        let rates = [1, 3, 5, 10, 20, 40].map { rate -> String in
            var warned = 0
            for _ in 0..<4000 {
                var total = 0.0
                for _ in 0..<rate where Double.random(in: 0..<1, using: &dice) < 0.5 {
                    total += sorted.randomElement(using: &dice)!
                }
                if total >= 0.15 - 1e-9 { warned += 1 }
            }
            return "\(rate):\(warned / 40)%"
        }
        throw Report(
            description: "LOSS check \(check) buffer \(buffer) n \(sorted.count) quiet \(ms(loss.quietLoss)) mean \(ms(mean)) p50 \(ms(sorted[150])) p95 \(ms(sorted[285])) max \(ms(sorted[299])) | \(rates.joined(separator: " "))"
        )
    }
}
