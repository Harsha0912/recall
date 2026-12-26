import Foundation
import Testing

@testable import RecallCore

private let madeUpFolder = URL(fileURLWithPath: "/made-up-recall-folder")

private func config(from json: String) throws -> RecallConfig {
    try UserSettings.decode(from: Data(json.utf8)).applied(
        to: RecallConfig(dataDirectory: madeUpFolder)
    )
}

@Test func tierDefaultsMatchThePlan() {
    #expect(TierDefaults.heavy.resolutionScale == 0.5)
    #expect(TierDefaults.heavy.maxFramesPerSecond == 1.0)
    #expect(TierDefaults.heavy.videoRetentionDays == 14)
    #expect(TierDefaults.light.resolutionScale == 0.5)
    #expect(TierDefaults.light.maxFramesPerSecond == 0.5)
    #expect(TierDefaults.light.videoRetentionDays == 7)
    #expect(TierDefaults.light.audioRetentionDays == 30)
    #expect(TierDefaults.heavy.relabelsSpeakers)
    #expect(!TierDefaults.light.relabelsSpeakers)
}

@Test func noSettingsGiveTheTierDefaultsAndTextFor90Days() {
    let config = RecallConfig(dataDirectory: madeUpFolder)

    let light = RetentionPolicy.resolve(config: config, hardware: .light)
    #expect(
        light
            == RetentionPolicy(
                videoDays: 7,
                audioDays: 30,
                textDays: 90,
                budgetBytes: 20_000_000_000,
                fitsFreeSpace: true
            )
    )
    let heavy = VisualRecordPolicy.resolve(config: config, hardware: .heavy)
    #expect(
        heavy == VisualRecordPolicy(enabled: true, resolutionScale: 0.5, maxFramesPerSecond: 1.0)
    )
}

@Test func theTierSettingOverridesTheHardware() throws {
    let config = try config(from: #"{"transcriptionTier": "light"}"#)

    #expect(config.transcriptionTier == .light)
    let policy = VisualRecordPolicy.resolve(config: config, hardware: .heavy)
    #expect(policy.resolutionScale == 0.5)
}

@Test func configValuesWinOverTierDefaults() throws {
    let config = try config(
        from: """
            {"visualRecord": {"enabled": false, "resolutionScale": 0.75,
                              "maxFramesPerSecond": 2, "retentionDays": 3},
             "audio": {"retentionDays": 10}}
            """
    )

    let visual = VisualRecordPolicy.resolve(config: config, hardware: .light)
    #expect(
        visual == VisualRecordPolicy(enabled: false, resolutionScale: 0.75, maxFramesPerSecond: 2)
    )
    let retention = RetentionPolicy.resolve(config: config, hardware: .light)
    #expect(
        retention
            == RetentionPolicy(
                videoDays: 3,
                audioDays: 10,
                textDays: 90,
                budgetBytes: 20_000_000_000,
                fitsFreeSpace: true
            )
    )
}

@Test(arguments: [
    (#"{"visualRecord": {"retention": 3}}"#, "Unknown keys: visualRecord.retention"),
    (#"{"audio": {"days": 3}}"#, "Unknown keys: audio.days"),
    (#"{"visualRecord": {"resolutionScale": 50}}"#, "visualRecord.resolutionScale is 50"),
    (#"{"visualRecord": {"maxFramesPerSecond": 0}}"#, "maxFramesPerSecond is 0"),
    (#"{"audio": {"retentionDays": 0}}"#, "audio.retentionDays is 0"),
    (#"{"transcriptionTier": "huge"}"#, "transcriptionTier must be \"auto\""),
    (#"{"visualRecord": true}"#, "visualRecord must be a group"),
])
func badMediaSettingsAreClearErrors(json: String, expectedText: String) {
    do {
        _ = try config(from: json)
        Issue.record("expected an error for \(json)")
    } catch let error as UserSettingsError {
        #expect(error.description.contains(expectedText), "\(error.description)")
    } catch {
        Issue.record("unexpected \(error)")
    }
}

@Test func oneFileHoldsEverySetting() throws {
    let config = try config(
        from: """
            {"transcriptionTier": "heavy",
             "audio": {"retentionDays": 20, "multilingual": true},
             "visualRecord": {"enabled": true, "retentionDays": 5},
             "hotKeys": {"pause": "ctrl+opt+cmd+J", "callMode": ""},
             "server": {"enabled": true, "port": 4040}}
            """
    )

    #expect(config.transcriptionTier == .heavy)
    #expect(config.audio.multilingual == true)
    #expect(config.visualRecord.retentionDays == 5)
    #expect(config.hotKeys.pause == "ctrl+opt+cmd+J")
    #expect(config.server.resolvedPort == 4040)
    #expect(throws: UserSettingsError.self) {
        try UserSettings.decode(from: Data(#"{"audio": {"multiLingual": true}}"#.utf8))
    }
}
