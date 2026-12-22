import AppKit
import Testing

@testable import RecallApp

private func brightness(_ hex: UInt32) -> Double {
    let parts = [hex >> 16 & 0xff, hex >> 8 & 0xff, hex & 0xff].map { part -> Double in
        let value = Double(part) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
}

private func contrast(_ first: UInt32, _ second: UInt32) -> Double {
    let values = [brightness(first), brightness(second)].sorted()
    return (values[1] + 0.05) / (values[0] + 0.05)
}

private func hex(_ color: NSColor, _ name: NSAppearance.Name) throws -> UInt32 {
    let appearance = try #require(NSAppearance(named: name))
    var found: NSColor?
    appearance.performAsCurrentDrawingAppearance { found = color.usingColorSpace(.sRGB) }
    let shown = try #require(found)
    return [shown.redComponent, shown.greenComponent, shown.blueComponent]
        .reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
}

@Test func paletteTextAndIconsCanBeReadInLightAndDark() {
    for tone in [RecallPalette.accentTone, RecallPalette.recordingTone] {
        #expect(contrast(tone.light, 0xf0f0f0) >= 4.5)
        #expect(contrast(tone.dark, 0x232323) >= 4.5)
        #expect(contrast(tone.lightContrast, 0xf0f0f0) > contrast(tone.light, 0xf0f0f0))
        #expect(contrast(tone.darkContrast, 0x232323) > contrast(tone.dark, 0x232323))
    }
}

@Test func whiteWordsCanBeReadOnAPaletteButton() {
    let tone = RecallPalette.buttonTone
    for fill in [tone.light, tone.dark, tone.lightContrast, tone.darkContrast] {
        #expect(contrast(fill, 0xffffff) >= 4.5)
    }
    for fill in [tone.light, tone.lightContrast] { #expect(contrast(fill, 0xf0f0f0) >= 3) }
    for fill in [tone.dark, tone.darkContrast] { #expect(contrast(fill, 0x232323) >= 3) }
}

@Test(arguments: [RecallPalette.accentTone, RecallPalette.buttonTone, RecallPalette.recordingTone])
func thePaletteFollowsLightDarkAndIncreaseContrast(tone: RecallPalette.Tone) throws {
    let usual = RecallPalette.color(
        tone,
        followsMacAccent: false,
        moreContrast: { false }
    )
    let clearer = RecallPalette.color(
        tone,
        followsMacAccent: false,
        moreContrast: { true }
    )
    #expect(try hex(usual, .aqua) == tone.light)
    #expect(try hex(usual, .darkAqua) == tone.dark)
    #expect(try hex(clearer, .aqua) == tone.lightContrast)
    #expect(try hex(clearer, .darkAqua) == tone.darkContrast)
}

@Test func anAccentColorChosenInMacOSWinsExceptForRecording() throws {
    let accent = RecallPalette.color(
        RecallPalette.accentTone,
        followsMacAccent: true,
        accentChosen: { true }
    )
    #expect(try hex(accent, .aqua) == hex(.controlAccentColor, .aqua))
    let recording = RecallPalette.color(
        RecallPalette.recordingTone,
        followsMacAccent: false,
        accentChosen: { true },
        moreContrast: { false }
    )
    #expect(try hex(recording, .aqua) == RecallPalette.recordingTone.light)
}

@Test func onlyAStoredChoiceCountsAsAChosenAccent() {
    #expect(!RecallPalette.macAccentChosen(stored: { _ in nil }))
    #expect(RecallPalette.macAccentChosen(stored: { $0 == "AppleAccentColor" ? -1 : nil }))
}
