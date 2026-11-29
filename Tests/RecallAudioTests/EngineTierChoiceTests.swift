import RecallCore
import Testing

@testable import RecallAudio

@Test func autoFollowsHardware() {
    #expect(chooseEngineTier(setting: .auto, hardware: .light) == .light)
    #expect(chooseEngineTier(setting: .auto, hardware: .heavy) == .heavy)
}

@Test func explicitSettingWinsOverHardware() {
    #expect(chooseEngineTier(setting: .light, hardware: .heavy) == .light)
    #expect(chooseEngineTier(setting: .heavy, hardware: .light) == .heavy)
}
