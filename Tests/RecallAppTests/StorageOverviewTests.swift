import RecallCore
import RecallKit
import Testing

@testable import RecallApp

private let policy = RetentionPolicy(videoDays: 7, audioDays: 30, textDays: 90)

private func overview(
    _ sizes: StoreSizes,
    perDay: StoreSizes? = nil,
    budget: Int64? = 10_000_000_000,
    free: Int64? = 50_000_000_000
) -> StorageOverview {
    StorageOverview(
        usage: StorageUsage(sizes: sizes, perDay: perDay),
        budget: budget,
        free: free,
        policy: policy
    )
}

@Test func storageSaysHowMuchOfTheLimitIsUsedAndWhenItIsReached() {
    let page = overview(
        StoreSizes(text: 1_000_000_000, video: 1_000_000_000),
        perDay: StoreSizes(video: 200_000_000)
    )
    #expect(page.summary.hasPrefix("Recall uses 2.0 GB of its 10.0 GB limit."))
    #expect(page.summary.hasSuffix("reaches the limit in about 40 days."))
    #expect(page.parts.map(\.name) == ["Text", "Video"])
    #expect(page.keeps.map(\.days) == ["7 days", "30 days", "90 days"])
}

@Test func storageWithoutALimitSaysOnlyTheSize() {
    let page = overview(StoreSizes(text: 5_000_000), budget: nil)
    #expect(page.summary == "Recall uses 5.0 MB on this Mac.")
}

@Test func lowDiskSpaceGetsAWarning() {
    #expect(overview(StoreSizes(), free: 50_000_000_000).lowDiskWarning == nil)
    #expect(overview(StoreSizes(), free: nil).lowDiskWarning == nil)
    let warning = overview(StoreSizes(), free: 5_000_000_000).lowDiskWarning
    #expect(warning?.hasPrefix("Your Mac has only 5.0 GB free.") == true)
}
