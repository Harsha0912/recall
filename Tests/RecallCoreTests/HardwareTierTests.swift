import Testing

@testable import RecallCore

private let gigabyte: UInt64 = 1024 * 1024 * 1024

@Test func eightGigabyteMacGetsLightTier() {
    #expect(HardwareTier.forMemory(bytes: 8 * gigabyte) == .light)
}

@Test func justUnderSixteenGigabytesGetsLightTier() {
    #expect(HardwareTier.forMemory(bytes: 16 * gigabyte - 1) == .light)
}

@Test func sixteenGigabyteMacGetsHeavyTier() {
    #expect(HardwareTier.forMemory(bytes: 16 * gigabyte) == .heavy)
}

@Test func sixtyFourGigabyteMacGetsHeavyTier() {
    #expect(HardwareTier.forMemory(bytes: 64 * gigabyte) == .heavy)
}
