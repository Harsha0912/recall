import CryptoKit
import Darwin
import Foundation
import RecallCore
import Testing

@testable import RecallAudio

enum MicReplay {
    enum Failure: Error {
        case invalidDirectory, invalidFixture, inconsistentOutput, baselineFailed
    }

    static let rate = AudioChunk.transcriptionSampleRate
    static let frame = Int((ChunkingRules.standard.frameLength * Double(rate)).rounded())
    static let origin = Date(timeIntervalSince1970: 1_700_000_000)
    static let names = ["control.wav", "included.wav", "allowed.wav"]

    static func fixtures() throws -> [[Float]] {
        try fixtures(
            at: ProcessInfo.processInfo.environment["RECALL_MIC_FIXTURE_DIR"],
            files: names.map { ($0, nil) }
        )
    }

    static func fixtures(at path: String?, files: [(String, String?)]) throws -> [[Float]] {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0)
        else { throw Failure.invalidDirectory }
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.invalidDirectory }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw Failure.invalidDirectory }
        return try files.map { name, digest in
            let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard file >= 0 else { throw Failure.invalidFixture }
            defer { close(file) }
            var status = stat()
            guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
                status.st_uid == geteuid(), status.st_nlink == 1,
                status.st_size >= off_t(44 + rate), status.st_size <= off_t(44 + rate * 2 * 20)
            else { throw Failure.invalidFixture }
            let size = Int(status.st_size)
            var bytes = [UInt8](repeating: 0, count: size + 1)
            let count = bytes.withUnsafeMutableBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return Darwin.read(file, base, buffer.count)
            }
            guard count == size else { throw Failure.invalidFixture }
            if let digest {
                let sha = SHA256.hash(data: Data(bytes.dropLast()))
                guard sha.map({ String(format: "%02x", $0) }).joined() == digest
                else { throw Failure.invalidFixture }
            }
            return try decode(bytes.dropLast())
        }
    }

    static func decode(_ bytes: ArraySlice<UInt8>) throws -> [Float] {
        func number(_ offset: Int, _ length: Int) -> Int {
            var value = 0
            for i in 0..<length { value |= Int(bytes[offset + i]) << (8 * i) }
            return value
        }
        guard bytes.startIndex == 0, bytes.count >= 44, bytes.count.isMultiple(of: 2),
            bytes[0..<4].elementsEqual("RIFF".utf8), number(4, 4) == bytes.count - 8,
            bytes[8..<16].elementsEqual("WAVEfmt ".utf8), number(16, 4) == 16,
            number(20, 2) == 1, number(22, 2) == 1, number(24, 4) == rate,
            number(28, 4) == rate * 2, number(32, 2) == 2, number(34, 2) == 16,
            bytes[36..<40].elementsEqual("data".utf8), number(40, 4) == bytes.count - 44
        else { throw Failure.invalidFixture }
        let samples = stride(from: 44, to: bytes.count, by: 2).map {
            Float(Int16(bitPattern: UInt16(number($0, 2)))) / 32768
        }
        guard samples.contains(where: { $0 != 0 }) else { throw Failure.invalidFixture }
        return samples
    }

    static func replay(
        _ label: String,
        _ signal: [Float],
        lead: Int = 40,
        report: Bool = false
    ) throws -> AudioGateCounts {
        let start = lead * frame
        let end = start + signal.count
        let tail = 101 * frame + (frame - end % frame) % frame
        let input =
            [Float](repeating: 0, count: start) + signal + [Float](repeating: 0, count: tail)
        var chunker = AudioChunker(stream: .mic, rules: .standard)
        chunker.enableGateCounts()
        var chunks = chunker.append(input, startingAt: origin)
        if let final = chunker.finish() { chunks.append(final) }
        guard let gates = chunker.gates, gates.frames == input.count / frame,
            gates.emitted == chunks.count,
            gates.opened == gates.emitted + gates.insufficientSpeech + gates.silent
                + gates.tooShort + gates.discarded
        else { throw Failure.inconsistentOutput }
        var preserved = 0
        var last = 0
        for chunk in chunks {
            let first = Int((chunk.startedAt.timeIntervalSince(origin) * Double(rate)).rounded())
            let limit = first + chunk.samples.count
            guard chunk.stream == .mic, chunk.sampleRate == rate, first >= last,
                limit <= input.count,
                input[first..<limit].elementsEqual(chunk.samples)
            else { throw Failure.inconsistentOutput }
            preserved += max(0, min(end, limit) - max(start, first))
            last = limit
        }
        guard chunks.isEmpty || preserved > 0 else { throw Failure.inconsistentOutput }
        guard report else { return gates }
        print(
            "case=\(label) frames=\(gates.frames) above=\(gates.aboveQuietest)"
                + " detected=\(gates.detected) opened=\(gates.opened) tooShort=\(gates.tooShort)"
                + " silent=\(gates.silent) insufficient=\(gates.insufficientSpeech)"
                + " discarded=\(gates.discarded) emitted=\(gates.emitted)"
                + " signalSamples=\(signal.count) preservedSamples=\(preserved)"
                + " preservedMS=\(Double(preserved) * 1000 / Double(rate))"
        )
        return gates
    }

    static func noise(_ count: Int, amplitude: Float) -> [Float] {
        var seed: UInt32 = 17
        return (0..<count).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return seed >> 31 == 0 ? amplitude : -amplitude
        }
    }
}

@Test func micGateBoundariesWithSyntheticNoise() throws {
    let frame = MicReplay.frame
    let silence = try MicReplay.replay("silence", [Float](repeating: 0, count: 100 * frame))
    #expect(silence.aboveQuietest == 0 && silence.detected == 0 && silence.emitted == 0)
    let quiet = try MicReplay.replay("quiet", MicReplay.noise(100 * frame, amplitude: 0.0005))
    #expect(quiet.aboveQuietest == 0 && quiet.opened == 0 && quiet.emitted == 0)
    var spike = [Float](repeating: 0, count: 10 * frame)
    spike[frame] = 1
    let impulse = try MicReplay.replay("spike", spike)
    #expect(impulse.detected == 1 && impulse.insufficientSpeech == 1 && impulse.emitted == 0)
    let room = MicReplay.noise(100 * frame, amplitude: 0.01)
    let steady = try MicReplay.replay("steady", room, lead: 0)
    #expect(steady.aboveQuietest == 100 && steady.detected == 0 && steady.emitted == 0)
    let onset = try MicReplay.replay("onset", room)
    #expect(onset.detected == 100 && onset.emitted == 1)
    let short = try MicReplay.replay("four", Array(room.prefix(4 * frame)))
    let hinge = try MicReplay.replay("five", Array(room.prefix(5 * frame)))
    #expect(short.detected == 4 && short.insufficientSpeech == 1 && short.emitted == 0)
    #expect(hinge.detected == 5 && hinge.emitted == 1)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_MIC_FIXTURE_DIR"] != nil))
func micThresholdFixtureReplay() throws {
    let fixtures = try MicReplay.fixtures()
    let frame = MicReplay.frame
    let silence = try MicReplay.replay(
        "silence",
        [Float](repeating: 0, count: 100 * frame),
        report: true
    )
    guard silence.aboveQuietest == 0, silence.detected == 0, silence.opened == 0,
        silence.emitted == 0
    else { throw MicReplay.Failure.baselineFailed }
    for (index, samples) in fixtures.enumerated() {
        let full = try MicReplay.replay("fixture\(index)_0dB", samples, report: true)
        guard full.aboveQuietest > 0, full.detected > 0, full.opened > 0, full.emitted > 0
        else { throw MicReplay.Failure.baselineFailed }
    }

    for (index, samples) in fixtures.enumerated() {
        for loss in [12, 24, 36, 48, 60] {
            let gain = Float(pow(10.0, -Double(loss) / 20))
            let counts = try MicReplay.replay(
                "fixture\(index)_-\(loss)dB",
                samples.map { $0 * gain },
                report: true
            )
            if loss == 60 { #expect(counts.aboveQuietest == 0 && counts.emitted == 0) }
        }
    }
}
