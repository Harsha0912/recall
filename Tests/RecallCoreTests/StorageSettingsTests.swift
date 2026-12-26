import Foundation
import Testing

@testable import RecallCore

private let madeUpFolder = URL(fileURLWithPath: "/made-up-recall-folder")

private func config(from json: String) throws -> RecallConfig {
    try UserSettings.decode(from: Data(json.utf8)).applied(
        to: RecallConfig(dataDirectory: madeUpFolder)
    )
}

@Test func eachTierHasAStorageBudgetAndTextIsKeptByDefault() {
    let heavy = RetentionPolicy.resolve(
        config: RecallConfig(dataDirectory: madeUpFolder),
        hardware: .heavy
    )
    let light = RetentionPolicy.resolve(
        config: RecallConfig(dataDirectory: madeUpFolder),
        hardware: .light
    )

    #expect(heavy.budgetBytes == 50_000_000_000)
    #expect(light.budgetBytes == 20_000_000_000)
    #expect(!heavy.deletesOldTextWhenFull)
    #expect(heavy.textDays == 90 && light.textDays == 90)
}

@Test func withoutABudgetSettingTheBudgetShrinksToAQuarterOfTheRoomRecallHas() {
    let policy = RetentionPolicy.resolve(
        config: RecallConfig(dataDirectory: madeUpFolder),
        hardware: .light
    )

    #expect(policy.budget(used: 3_000_000_000, free: 15_000_000_000) == 4_500_000_000)
    #expect(policy.budget(used: 10_000_000_000, free: 500_000_000_000) == 20_000_000_000)
    #expect(policy.budget(used: 0, free: 400_000_000) == 1_000_000_000)
    #expect(policy.budget(used: 3_000_000_000, free: nil) == 20_000_000_000)
}

@Test func onALowDiskTheLimitIsWhatRecallUsesLessWhatItJustAdded() {
    let policy = RetentionPolicy.resolve(
        config: RecallConfig(dataDirectory: madeUpFolder),
        hardware: .light
    )
    let used: Int64 = 15_000_000_000

    #expect(policy.limit(used: used, free: 1_000_000_000, added: 0) == used)
    #expect(policy.limit(used: used, free: 1_000_000_000, added: 400) == used - 400)
    #expect(policy.limit(used: used, free: 1_000_000_000, added: -400) == used)
    #expect(policy.limit(used: used, free: 0, added: used) == used / 4)
    #expect(policy.limit(used: 30_000_000_000, free: 0, added: 0) == 20_000_000_000)
    #expect(policy.limit(used: used, free: 500_000_000_000, added: 400) == 20_000_000_000)
    #expect(policy.limit(used: used, free: nil, added: 400) == 20_000_000_000)
    #expect(policy.keepsHistory(used: used, free: 1_000_000_000))
    #expect(!policy.keepsHistory(used: used, free: 500_000_000_000))
    #expect(!policy.keepsHistory(used: 30_000_000_000, free: 0))
}

@Test func theStorageSettingsSetTheBudgetAndTheTextRule() throws {
    let config = try config(
        from: """
            {"storage": {"budgetGB": 2.5, "deleteOldTextWhenFull": true,
                         "textRetentionDays": 365}}
            """
    )

    let policy = RetentionPolicy.resolve(config: config, hardware: .heavy)
    #expect(policy.budgetBytes == 2_500_000_000)
    #expect(policy.budget(used: 0, free: 1_000_000_000) == 2_500_000_000)
    #expect(policy.limit(used: 9_000_000_000, free: 0, added: 0) == 2_500_000_000)
    #expect(!policy.keepsHistory(used: 9_000_000_000, free: 0))
    #expect(policy.deletesOldTextWhenFull)
    #expect(policy.textDays == 365)
}

@Test(arguments: [
    (#"{"storage": {"budget": 3}}"#, "Unknown keys: storage.budget"),
    (#"{"storage": {"budgetGB": 0}}"#, "storage.budgetGB is 0"),
    (#"{"storage": {"textRetentionDays": 0}}"#, "storage.textRetentionDays is 0"),
])
func badStorageSettingsAreClearErrors(json: String, expectedText: String) {
    do {
        _ = try config(from: json)
        Issue.record("expected an error for \(json)")
    } catch let error as UserSettingsError {
        #expect(error.description.contains(expectedText), "\(error.description)")
    } catch {
        Issue.record("unexpected \(error)")
    }
}
