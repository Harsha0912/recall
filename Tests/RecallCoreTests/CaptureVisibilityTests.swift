import RecallCore
import Testing

@Test func localOnlyWinsWhenTwoVisibilitiesMeet() {
    let eligible = CaptureVisibility.eligible
    let one = CaptureVisibility.localOnly(windowIDs: [1])
    let two = CaptureVisibility.localOnly(windowIDs: [2])

    #expect(eligible.merged(with: eligible) == .eligible)
    #expect(eligible.merged(with: one) == one)
    #expect(one.merged(with: eligible) == one)
    #expect(one.merged(with: two) == .localOnly(windowIDs: [1, 2]))
    #expect(!eligible.isLocalOnly)
    #expect(one.isLocalOnly)
    #expect(CaptureVisibility.localOnly(windowIDs: []).isLocalOnly)
}
