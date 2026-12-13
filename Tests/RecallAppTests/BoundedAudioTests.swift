import AVFoundation
@testable import RecallAudio
import Testing

@testable import RecallApp

private func toneWithSilentMiddle() -> Data {
    var wav = Data("RIFF".utf8)
    wav.append(contentsOf: [0x24, 0x7d, 0, 0])
    wav.append(contentsOf: "WAVEfmt ".utf8)
    wav.append(contentsOf: [16, 0, 0, 0, 1, 0, 1, 0, 0x80, 0x3e, 0, 0])
    wav.append(contentsOf: [0, 0x7d, 0, 0, 2, 0, 16, 0])
    wav.append(contentsOf: "data".utf8)
    wav.append(contentsOf: [0, 0x7d, 0, 0])
    for frame in 0..<16_000 {
        let tone: Int16 = frame % 32 < 16 ? 8192 : -8192
        let sample: Int16 = (4000..<12_000).contains(frame) ? 0 : tone
        withUnsafeBytes(of: sample.littleEndian) { wav.append(contentsOf: $0) }
    }
    return wav
}

@Test func clipOmitsBothAdjacentTones() async throws {
    let clip = try await BoundedAudio.clip(data: toneWithSilentMiddle(), range: 0.25...0.75)
    let player = try AVAudioPlayer(data: clip)
    #expect(player.duration == 0.5)
    #expect(clip.suffix(16_000).allSatisfy { $0 == 0 })
}

@Test func clipKeepsOnlyWholeFramesAndClampsToEnd() async throws {
    let clip = try await BoundedAudio.clip(data: toneWithSilentMiddle(), range: 0.75001...2)
    let player = try AVAudioPlayer(data: clip)
    #expect(abs(player.duration * 16_000 - 3999) < 0.001)
    #expect(clip.suffix(7998).contains { $0 != 0 })
}

@Test func clipRejectsEmptyOverlapAndMalformedAudio() async {
    await #expect(throws: CocoaError.self) {
        try await BoundedAudio.clip(data: toneWithSilentMiddle(), range: 1...2)
    }
    await #expect(throws: CocoaError.self) {
        try await BoundedAudio.clip(data: Data(), range: 0...1)
    }
}

@Test func clipFromSavedAACStopsAtTheTranscriptBoundary() async throws {
    let target = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".m4a"
    )
    defer { try? FileManager.default.removeItem(at: target) }
    let samples = (0..<48_000).map { index -> Float in
        if (16_000..<32_000).contains(index) { return 0 }
        return 0.3 * sin(Float(index) * 0.17)
    }
    try AACFileWriter.write(samples, to: target)
    let data = try Data(contentsOf: target)
    let silence = try await BoundedAudio.clip(data: data, range: 1.2...1.8)
    let player = try AVAudioPlayer(data: silence)
    #expect(abs(player.duration - 0.6) < 0.0001)
    #expect(silence.dropFirst(44).allSatisfy { $0 == 0 })
    let speech = try await BoundedAudio.clip(data: data, range: 2.2...2.8)
    #expect(speech.dropFirst(44).contains { $0 > 0 })
}
