import FluidAudio
import Testing

@testable import RecallAudio

@Test(arguments: [AsrModelVersion.v2, .v3])
func longClipsAreTranscribedOneWindowAtATimeAndNothingElseChanges(version: AsrModelVersion) {
    #expect(ASRConfig.default.parallelChunkConcurrency == 4)
    let expected = ASRConfig(
        tdtConfig: TdtConfig(blankId: version.blankId),
        encoderHiddenSize: version.encoderHiddenSize,
        parallelChunkConcurrency: 1
    )

    #expect(String(describing: ParakeetEngine.config(for: version)) == String(describing: expected))
}
