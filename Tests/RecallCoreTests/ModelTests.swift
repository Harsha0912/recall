import Foundation
import Testing

@testable import RecallCore

@Test func momentSurvivesJSONRoundTrip() throws {
    let moment = Moment(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000),
        appName: "Safari",
        bundleID: "com.apple.Safari",
        windowTitle: "Swift docs",
        url: "https://swift.org",
        text: "Hello",
        source: .accessibility
    )

    let data = try JSONEncoder().encode(moment)
    let decoded = try JSONDecoder().decode(Moment.self, from: data)

    #expect(decoded == moment)
}

@Test func configDefaultsPointAtHomeRecallFolder() {
    let config = RecallConfig()

    #expect(config.dataDirectory.lastPathComponent == "Recall")
    #expect(config.transcriptionTier == .auto)
    #expect(config.exclusions == .defaults)
}

@Test func redactorLeavesPlainTextAlone() {
    let text = "Meeting notes for Tuesday"

    #expect(Redactor().redact(text) == text)
}
