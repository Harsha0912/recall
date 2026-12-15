import Foundation
import RecallAudio
import RecallCore
import Testing

private let card = RedactionRule.cardNumber.mask

@Test func cardDigitsWrittenAsNumeralsAreMasked() {
    let text = TranscriptRedactor().redact("it is 4242 4242 4242 4242 thanks")

    #expect(!text.contains("4242"))
}

@Test func cardDigitsSpokenAsWordsAreMasked() {
    let spoken = "four two four two four two four two four two four two four two four two"

    #expect(TranscriptRedactor().redact("card \(spoken) ok") == "card \(card) ok")
}

@Test func spokenDigitsWithCommasAndCapitalsAreMasked() {
    let spoken =
        "Four, two, four, two, four, two, four, two, four, two, four, two, four, two, four, two."

    #expect(TranscriptRedactor().redact(spoken) == card)
}

@Test func shortRunsOfSpokenDigitsAreKept() {
    let text = "call me at five five five one two three four"

    #expect(TranscriptRedactor().redact(text) == text)
}

@Test func longSpokenNumbersThatAreNotCardsAreKept() {
    let text = Array(repeating: "one", count: 13).joined(separator: " ")

    #expect(TranscriptRedactor().redact(text) == text)
}

@Test func spokenPasswordsAreMaskedLikeTypedOnes() {
    let text = TranscriptRedactor().redact("my password is hunter2")

    #expect(!text.contains("hunter2"))
}

private let spokenAt = Date(timeIntervalSince1970: 1_000)

private func redactedAfter(
    _ cue: String,
    _ text: String,
    gap: TimeInterval = 0.7
) -> String {
    TranscriptRedactor().redact(
        text,
        startingAt: spokenAt.addingTimeInterval(gap),
        after: TranscriptRedactor.Spoken(redactedText: cue, endedAt: spokenAt)
    )
}

@Test func aPasswordSpokenInTheNextSegmentIsMasked() {
    let text = redactedAfter("So my password is.", "hunter2 correct horse")

    #expect(!text.contains("hunter2"))
    #expect(text.hasPrefix(RedactionRule.passwordSentence.mask))
}

@Test func aPinSpokenInTheNextSegmentIsMasked() {
    let text = redactedAfter("the door passcode is", "481592.")

    #expect(!text.contains("481592"))
}

@Test(arguments: ["my PIN is.", "security code:"])
func aNumericCodeAfterAPauseUsesTheSharedPINRule(cue: String) {
    #expect(redactedAfter(cue, "4815") == RedactionRule.pinSentence.mask)
}

@Test func ordinarySpeechInTheNextSegmentIsKept() {
    let text = "the weather was nice"

    #expect(redactedAfter("We met at the cafe.", text) == text)
}

@Test func speechLongAfterThePasswordCueIsKept() {
    let text = "hunter2 correct horse"

    #expect(redactedAfter("my password is", text, gap: 30) == text)
}

@Test func secretsInTheSegmentItselfAreStillMasked() {
    let text = redactedAfter("we met at", "card 4242 4242 4242 4242 thanks")

    #expect(!text.contains("4242"))
}

@Test func aCardSpokenAfterAPasswordCueIsStillMaskedWhole() {
    let text = redactedAfter("my password is", "4111 1111 1111 1111")

    #expect(!text.contains("1111"))
}

@Test func wordsSplitIntoSegmentsAtPausesAndSentenceEnds() {
    let words = [
        TimedWord(text: "Hello", start: 0, end: 0.3),
        TimedWord(text: "there.", start: 0.35, end: 0.6),
        TimedWord(text: "Next", start: 0.7, end: 0.9),
        TimedWord(text: "part", start: 2, end: 2.3),
    ]

    let segments = TranscriptSegmentBuilder.segments(from: words)

    #expect(segments.map(\.text) == ["Hello there.", "Next", "part"])
    #expect(segments.first?.start == 0)
    #expect(segments.first?.end == 0.6)
}

@Test func noSegmentRunsLongerThanTheLimit() {
    let words = (0..<40).map {
        TimedWord(text: "w", start: Double($0) * 0.5, end: Double($0) * 0.5 + 0.4)
    }

    let segments = TranscriptSegmentBuilder.segments(from: words)

    #expect(segments.count > 1)
    #expect(segments.allSatisfy { $0.end - $0.start <= TranscriptSegmentBuilder.maximumSeconds })
}

@Test func soundLevelTellsSilenceFromSpeech() {
    #expect(!AudioLevel.hasSound(silentSecond))
    #expect(!AudioLevel.hasSound([]))
    #expect(AudioLevel.hasSound(loudSecond))
    #expect(abs(AudioLevel.rms([0.5, -0.5]) - 0.5) < 0.0001)
}
