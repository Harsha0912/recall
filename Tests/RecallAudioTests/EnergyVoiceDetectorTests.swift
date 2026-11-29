import Foundation
import Testing

@testable import RecallAudio

/// The share of 30 ms frames the detector calls speech.
private func speechShare(_ audio: [Float], detector: inout EnergyVoiceDetector) -> Double {
    let frame = 480
    let frames = stride(from: 0, to: audio.count - frame + 1, by: frame).map {
        Array(audio[$0..<$0 + frame])
    }
    let speech = frames.filter { detector.isSpeech($0) }.count
    return Double(speech) / Double(max(frames.count, 1))
}

@Test func silenceIsNeverSpeech() {
    var detector = EnergyVoiceDetector()

    #expect(speechShare(TestAudio.silence(seconds: 5), detector: &detector) == 0)
}

@Test func steadyNoiseIsNotSpeech() {
    var detector = EnergyVoiceDetector()

    #expect(speechShare(TestAudio.noise(seconds: 10), detector: &detector) < 0.01)
}

@Test func syllablesOverNoiseAreSpeech() {
    var detector = EnergyVoiceDetector()
    _ = speechShare(TestAudio.noise(seconds: 1), detector: &detector)

    // The tone is on half the time, so about half the frames are speech.
    #expect(speechShare(TestAudio.syllables(seconds: 10), detector: &detector) > 0.4)
}

@Test func aFanThatStartsBecomesSilenceAfterAFewSeconds() {
    var detector = EnergyVoiceDetector()
    _ = speechShare(TestAudio.noise(seconds: 3, level: 0.003), detector: &detector)

    // 20 dB louder: speech at first, background again within about 6 seconds.
    let loud = TestAudio.noise(seconds: 12, level: 0.03)
    let firstSecond = speechShare(Array(loud[0..<16_000]), detector: &detector)
    _ = speechShare(Array(loud[16_000..<144_000]), detector: &detector)
    let lastThreeSeconds = speechShare(Array(loud[144_000...]), detector: &detector)

    #expect(firstSecond > 0.9)
    #expect(lastThreeSeconds < 0.05)
}
