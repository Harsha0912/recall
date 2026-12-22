import FluidAudio
import Testing

@testable import RecallAudio

@Test func longClipsAreTranscribedOneWindowAtATime() {
    for version in [AsrModelVersion.v2, .v3] {
        let ours = ParakeetEngine.config(for: version)
        let theirs = ASRConfig.default
        #expect(ours.parallelChunkConcurrency == 1)
        #expect(ours.tdtConfig.blankId == version.blankId)
        #expect(ours.encoderHiddenSize == version.encoderHiddenSize)
        #expect(ours.melChunkContextOverride == theirs.melChunkContextOverride)
        #expect(ours.seamGapRepair == theirs.seamGapRepair)
        #expect(ours.seamGapRepairMinGapSeconds == theirs.seamGapRepairMinGapSeconds)
        #expect(ours.seamTimingRealignment == theirs.seamTimingRealignment)
        #expect(ours.dualDecodeArbitration == theirs.dualDecodeArbitration)
    }
}
