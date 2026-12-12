import RecallCore
import Testing

@Test func autoFollowsHardware() {
    #expect(TranscriptionTier.auto.resolved(for: .light) == .light)
    #expect(TranscriptionTier.auto.resolved(for: .heavy) == .heavy)
}

@Test func explicitSettingWinsOverHardware() {
    #expect(TranscriptionTier.light.resolved(for: .heavy) == .light)
    #expect(TranscriptionTier.heavy.resolved(for: .light) == .heavy)
}
