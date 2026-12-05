import Foundation
import RecallCore
import Testing

private func policy(_ json: String, hardware: HardwareTier = .heavy) throws -> OCRFallbackPolicy {
    let settings = try UserSettings.decode(from: Data(json.utf8))
    return OCRFallbackPolicy.resolve(
        config: try settings.applied(to: RecallConfig()),
        hardware: hardware
    )
}

@Test func ocrFallbackIsOnByDefaultOnlyOnTheHeavyTier() throws {
    #expect(try policy("{}") == .on)
    #expect(try policy("{}", hardware: .light) == .offOnThisTier)
    #expect(try policy(#"{"transcriptionTier": "light"}"#) == .offOnThisTier)
}

@Test func theConfigFileTurnsOCRFallbackOffOrOn() throws {
    #expect(try policy(#"{"visualRecord": {"ocrFallback": false}}"#) == .offInSettings)
    #expect(
        try policy(#"{"visualRecord": {"ocrFallback": true}}"#, hardware: .light) == .on
    )
    #expect(OCRFallbackPolicy.offInSettings.text.contains("visualRecord.ocrFallback"))
}

@Test func ocrFallbackIsOffWhenTheVisualRecordIsOff() throws {
    let json = #"{"visualRecord": {"enabled": false, "ocrFallback": true}}"#
    #expect(try policy(json) == .offWithVisualRecord)
    #expect(!OCRFallbackPolicy.offWithVisualRecord.isOn)
}

@Test func aMisspelledOCRKeyIsAnError() {
    #expect(throws: UserSettingsError.self) {
        try UserSettings.decode(from: Data(#"{"visualRecord": {"ocrFalback": false}}"#.utf8))
    }
}
