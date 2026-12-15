import AVFoundation
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp

private let sampleRate = 16_000
private let cueFrames = 4_000
private let beforeCue: Int16 = -8_192
private let afterCue: Int16 = -16_384

private func markedWave(start: Int) -> Data {
    let frameCount = 8 * sampleRate
    var samples = [Int16](repeating: beforeCue.littleEndian, count: start)
    samples += (1...cueFrames).map { Int16($0).littleEndian }
    samples += repeatElement(afterCue.littleEndian, count: frameCount - samples.count)

    var wave = Data("RIFF".utf8)
    func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) }
    }
    append(UInt32(36 + frameCount * 2))
    wave.append(contentsOf: "WAVEfmt ".utf8)
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(UInt32(sampleRate))
    append(UInt32(sampleRate * 2))
    append(UInt16(2))
    append(UInt16(16))
    wave.append(contentsOf: "data".utf8)
    append(UInt32(frameCount * 2))
    samples.withUnsafeBytes { wave.append(contentsOf: $0) }
    return wave
}

@MainActor @Test(arguments: [992, 1_000, 1_001, 1_012, 2_992, 3_012, 4_992, 5_012])
func clipSeeksKeepInteriorSamplesWithoutAdjacentAudio(startMS: Int) async throws {
    let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let start = startMS * sampleRate / 1_000
    let wave = markedWave(start: start)
    let segment = AudioSegment(
        id: 1,
        stream: .mic,
        file: "synthetic.wav",
        startedAt: origin,
        endedAt: origin.addingTimeInterval(8),
        bytes: wave.count
    )
    let record = TranscriptRecord(
        audioSegmentID: 1,
        stream: .mic,
        startedAt: origin.addingTimeInterval(Double(start) / Double(sampleRate)),
        endedAt: origin.addingTimeInterval(Double(start + cueFrames) / Double(sampleRate)),
        text: "Synthetic cue"
    )
    let range = try #require(
        MomentDetailTimeline.audioRange(record: record, segment: segment, duration: 8)
    )
    let clip = try await BoundedAudio.clip(data: wave, range: range)
    try #require(clip.count >= 44 && (clip.count - 44).isMultiple(of: 2))
    let samples = clip.withUnsafeBytes { bytes in
        stride(from: 44, to: bytes.count, by: 2).map { offset in
            Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
        }
    }
    #expect(!samples.contains(beforeCue))
    #expect(!samples.contains(afterCue))
    try #require((cueFrames - 1...cueFrames).contains(samples.count))
    let leading = Int(try #require(samples.first)) - 1
    let trailing = cueFrames - leading - samples.count
    try #require(leading >= 0 && trailing >= 0)
    let first = Double(start + leading)
    let pastLast = first + Double(samples.count)
    #expect((0..<1).contains(first - range.lowerBound * Double(sampleRate)))
    #expect((0..<1).contains(range.upperBound * Double(sampleRate) - pastLast))
    #expect(samples == (1 + leading...cueFrames - trailing).map { Int16($0) })

    let audio = try AVAudioPlayer(data: clip)
    #expect((audio.duration * Double(sampleRate)).rounded() == Double(samples.count))
    let model = MomentDetailModel()
    defer { model.stop() }
    model.audioRange = 0...audio.duration
    for target in [3_200, 800, 2_000, 3_200] {
        model.seek(to: Double(target) / Double(sampleRate))
        let local = Int((model.position * Double(sampleRate)).rounded())
        try #require(samples.indices.contains(local))
        #expect(local == target)
        #expect(Int(samples[local]) == target + leading + 1)
    }
    print(
        "clipSeek startMS=\(startMS) leadingFramesOmitted=\(leading) trailingFramesOmitted=\(trailing)"
    )
}
