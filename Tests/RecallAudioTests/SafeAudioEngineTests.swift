import AVFoundation
import RecallAudioEngine
import Testing

@Test func aTapThatMacOSRefusesIsAnErrorAndNotACrash() throws {
    let engine = AVAudioEngine()
    let mixer = AVAudioMixerNode()
    engine.attach(mixer)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    try SafeAudioEngine.installTap(on: mixer, bufferSize: 4096, format: format) { _, _ in }

    #expect(throws: (any Error).self) {
        try SafeAudioEngine.installTap(on: mixer, bufferSize: 4096, format: format) { _, _ in }
    }

    mixer.removeTap(onBus: 0)
}
