import CryptoKit
import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let rate = AudioChunk.transcriptionSampleRate

private func referenceSlots(in directory: String?) throws -> [[Float]] {
    let lead = TestAudio.silence(seconds: 0.1)
    let tail = TestAudio.silence(seconds: 0.15)
    guard let directory else {
        return (0..<8).map { index in
            let tone = TestAudio.tone(seconds: 0.75, frequency: Double(610 + 73 * index))
            return lead + tone + tail
        }
    }
    let clips = try MicReplay.fixtures(
        at: directory,
        files: [
            ("included.wav", "fbbf02b0d1dddfad4856a381edf0512bfc977491faeb3dbdf780a986837bf2f9"),
            ("allowed.wav", "587a006f5273aace5b3232d0b0b7c1996ac20ee9d0168c77f8f6adb104765264"),
        ]
    )
    let length = rate * 3 / 4
    var slots = [[Float]]()
    for clip in clips {
        try #require(clip.count >= 4 * length)
        for index in 0..<4 {
            let start = (clip.count - length) * index / 3
            slots.append(lead + Array(clip[start..<(start + length)]) + tail)
        }
    }
    return slots
}

@Test func pairedReplayMarkersAreDistinctAndRequireNoFixture() throws {
    let slots = try referenceSlots(in: nil)
    #expect(Set(slots).count == 8)
    #expect(slots.allSatisfy { $0.count == rate })
    #expect(throws: MicReplay.Failure.self) { try referenceSlots(in: "") }
}

private struct Observation: Encodable {
    let fixture: String
    let scenario: String
    let route: String
    let digest: String
    var slots: [Int] = []
    var excluded = 0
    var samples = 0
    var firstMS: Int?
    var unmatched = 0
}

private enum Trial: String, CaseIterable {
    case silence, ambient, music, paired, echo, pause, restart, exclusion, broken, leaked

    func replay(_ references: [[Float]], fixture: String) async throws {
        var tiles = references
        if self == .echo {
            for slot in 0..<4 {
                for i in (rate / 8)..<rate {
                    tiles[slot][i] += 0.3 * references[slot][i - rate / 8]
                }
            }
        }
        let quiet = TestAudio.silence(seconds: 1)
        let music = [262, 330, 392, 523].map { note in
            TestAudio.silence(seconds: 0.1) + TestAudio.tone(seconds: 0.9, frequency: Double(note))
        }
        tiles += music
        let low: Float = -0.000007654321
        let high: Float = -0.8125
        let canary = (0..<rate).map { $0 % (rate / 2) < rate / 10 ? low : high }
        let mic: [[Float]]
        let system: [[Float]]
        switch self {
        case .leaked:
            mic = [canary, canary]
            system = mic
        case .silence:
            mic = [quiet, quiet]
            system = mic
        case .ambient:
            mic = Array(repeating: TestAudio.noise(seconds: 1, level: 0.001), count: 2)
            system = mic
        case .music:
            mic = Array(repeating: quiet, count: 4)
            system = music
        default:
            mic = self == .broken ? [tiles[0], tiles[5], tiles[2], tiles[3]] : Array(tiles[0..<4])
            system = Array(tiles[4..<8])
        }
        let allowed = AudioSilence(bundleIDs: [])
        let blocked = AudioSilence(bundleIDs: [], everything: true, reason: "synthetic")
        let rig = try SystemAudioRig(
            withMic: true,
            silence: self == .exclusion ? blocked : allowed,
            keepsSilence: false
        )
        defer { try? FileManager.default.removeItem(at: rig.testFolder) }
        let input = try #require(rig.mic)
        let active = RecordingState(callMode: true)
        try await rig.recorder.start()
        await rig.recorder.apply(active)
        var start = 0
        if self == .pause || self == .exclusion {
            if self == .pause {
                await rig.recorder.apply(RecordingState(paused: true, callMode: true))
            } else {
                try #require(rig.source.filters.last == .hearingNothing)
            }
            let forbidden = canary + canary
            rig.source.push(forbidden, startingAt: rig.at(0))
            if self == .pause { input.push(forbidden, startingAt: rig.at(0)) }
            start = 2
            rig.clock.set(rig.at(2))
            rig.survey.set(allowed)
            await rig.recorder.apply(active)
            await rig.survey(at: 2)
        }
        for i in mic.indices {
            if self == .restart && i == 2 {
                _ = await rig.finish()
                try await rig.recorder.start()
                await rig.recorder.apply(active)
            }
            let time = Double(start + i)
            let stamp = rig.at(time)
            input.push(mic[i], startingAt: stamp)
            rig.source.push(system[i], startingAt: stamp)
            await rig.survey(at: time + 1)
        }
        _ = await rig.finish()
        for (stream, track) in [(AudioStream.mic, mic), (.system, system)] {
            let prefix =
                self == .pause || (self == .exclusion && stream == .system) ? [canary, canary] : []
            let hash = (prefix + track).flatMap { $0 }.withUnsafeBytes { SHA256.hash(data: $0) }
            var row = Observation(
                fixture: fixture,
                scenario: rawValue,
                route: stream.rawValue,
                digest: Data(hash).base64EncodedString()
            )
            for chunk in rig.handler.chunks where chunk.stream == stream {
                try #require(chunk.audioSegmentID != nil)
                let resume = rig.at(self == .restart ? 2 : Double(start))
                if row.firstMS == nil, chunk.endedAt > resume {
                    let offset = chunk.startedAt.timeIntervalSince(resume)
                    row.firstMS = Int((offset * 1000).rounded())
                }
                row.excluded += chunk.samples.filter { $0 == high || $0 == low }.count
                row.samples += chunk.samples.count
                for pos in stride(from: 0, to: chunk.samples.count, by: rate) {
                    let part = chunk.samples[pos..<min(pos + rate, chunk.samples.count)]
                    if let id = tiles.firstIndex(where: { part.elementsEqual($0) }) {
                        row.slots.append(id)
                    } else {
                        row.unmatched += part.count
                    }
                }
            }
            print("REPLAY " + String(decoding: try JSONEncoder().encode(row), as: UTF8.self))
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_PAIRED_REPLAY"] == "1"))
func pairedSyntheticAudioReplay() async throws {
    let directory = ProcessInfo.processInfo.environment["RECALL_PAIRED_FIXTURE_DIR"]
    let references = try referenceSlots(in: directory)
    let fixture = directory == nil ? "signal-markers" : "elevenlabs-reference-slots"
    for trial in Trial.allCases { try await trial.replay(references, fixture: fixture) }
}
