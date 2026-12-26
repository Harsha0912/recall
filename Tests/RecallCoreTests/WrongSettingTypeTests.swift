import Foundation
import Testing

@testable import RecallCore

private func problem(_ json: String) -> String? {
    do {
        _ = try UserSettings.decode(from: Data(json.utf8))
        return nil
    } catch {
        return (error as? UserSettingsError)?.description
    }
}

@Test(arguments: [
    (#"{"claudeHiddenBundleIDs": "com.example.app"}"#, "claudeHiddenBundleIDs must be a list"),
    (#"{"claudeHiddenBundleIDs": ["com.example.app", 5]}"#, "claudeHiddenBundleIDs must be a list"),
    (#"{"claudeHiddenHosts": {"bank.com": true}}"#, "claudeHiddenHosts must be a list of sites"),
    (#"{"aiHiddenIntervals": "today"}"#, "aiHiddenIntervals must be a list of timed hides"),
    (#"{"aiHiddenIntervals": [{"bundleID": "a"}]}"#, "aiHiddenIntervals must be a list of timed"),
    (
        #"{"aiHiddenIntervals": [{"bundleID": "a", "start": 2, "end": 1}]}"#,
        "aiHiddenIntervals must be a list of timed"
    ),
    (#"{"excludedHosts": [null]}"#, "excludedHosts must be a list of sites"),
    (#"{"recordPrivateWindows": "no"}"#, "recordPrivateWindows must be true or false"),
    (#"{"server": {"port": "3939"}}"#, "server.port must be a whole number"),
    (#"{"server": {"allowedOrigins": [1]}}"#, "server.allowedOrigins must be a list"),
    (#"{"storage": {"textRetentionDays": 1.5}}"#, "storage.textRetentionDays must be a whole"),
    (#"{"hotKeys": {"pause": 5}}"#, "hotKeys.pause must be keys in quotes"),
])
func aWrongTypeNamesItsOwnSetting(json: String, expected: String) {
    let text = problem(json) ?? ""
    #expect(text.hasPrefix(expected), "\(text)")
    let others = UserSettings.CodingKeys.allCases.map(\.rawValue).filter {
        !expected.hasPrefix($0)
    }
    for key in others where key.count > 7 { #expect(!text.contains(key), "\(text)") }
}

@Test(arguments: ["1.5", "-0.5", "1e30", "\"7\"", "true"])
func aNumberThatIsNotWholeNamesItsOwnSetting(value: String) {
    for (group, name) in [
        ("storage", "textRetentionDays"), ("audio", "retentionDays"),
        ("visualRecord", "retentionDays"), ("server", "port"),
    ] {
        let text = problem(#"{"\#(group)": {"\#(name)": \#(value)}}"#) ?? ""
        #expect(text == "\(group).\(name) must be a whole number.", "\(value)")
    }
}

@Test func theWrongSettingIsNamedAmongRightOnes() {
    let text = problem(
        #"""
        {"excludedHosts": ["bank.com"], "captureIntervalSeconds": 2.5,
         "audio": {"multilingual": true, "retentionDays": 7},
         "server": {"enabled": true, "port": 3939.5, "allowedOrigins": []}}
        """#
    )
    #expect(text == "server.port must be a whole number.")
}

@Test func everySettingIsNamedWhenItsTypeIsWrong() {
    for key in UserSettings.CodingKeys.allCases {
        let wrong = key == .captureIntervalSeconds ? "true" : "5"
        let text = problem("{\"\(key.rawValue)\": \(wrong)}") ?? ""
        #expect(text.hasPrefix("\(key.rawValue) must be "), "\(text)")
    }
    let inside: [(String, [String])] = [
        ("visualRecord", VisualRecordSettings.CodingKeys.allCases.map(\.rawValue)),
        ("audio", AudioSettings.CodingKeys.allCases.map(\.rawValue)),
        ("storage", StorageSettings.CodingKeys.allCases.map(\.rawValue)),
        ("server", ServerSettings.CodingKeys.allCases.map(\.rawValue)),
        ("hotKeys", HotKeySettings.CodingKeys.allCases.map(\.rawValue)),
    ]
    for (group, names) in inside {
        for name in names {
            let text = problem("{\"\(group)\": {\"\(name)\": {}}}") ?? ""
            #expect(text.hasPrefix("\(group).\(name) must be "), "\(text)")
        }
    }
}
