import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

@Test(arguments: [
    ("I am Anjali.", "Anjali"),
    ("Hi, I'm Anjali and I work on Recall.", "Anjali"),
    ("Hello everyone, my name is Harsha.", "Harsha"),
    ("Yeah, so I’m Priya.", "Priya"),
])
func aSelfIntroductionGivesTheName(text: String, name: String) {
    #expect(SpeakerIntroductions.name(in: text) == name)
}

@Test(arguments: [
    "I am going to share my screen.",
    "I'm sure that works.",
    "This is Monday's plan.",
    "This is Monday.",
    "I'm Sorry, say that again.",
    "And this is Harsha, my brother.",
    "This is Priya, she joins us today.",
    "Hi, this is Harsha speaking.",
    "I'm Anjali's brother.",
    "my name is anjali",
    "I'm OK with that.",
    "What I am Doing is fine.",
])
func ordinarySentencesAreNotIntroductions(text: String) {
    #expect(SpeakerIntroductions.name(in: text) == nil)
}

private func record(_ stream: AudioStream, _ speaker: String?, _ text: String) -> TranscriptRecord {
    let start = Date(timeIntervalSince1970: 0)
    return TranscriptRecord(
        stream: stream,
        startedAt: start,
        endedAt: start.addingTimeInterval(1),
        speaker: speaker,
        text: text
    )
}

@Test func aSpeakerWhoIntroducesThemselvesIsShownByName() {
    let records = [
        record(.mic, "Me", "Hi, I'm Harsha."),
        record(.mic, "Speaker 2", "Hello."),
        record(.mic, "Me", "Let's start."),
        record(.system, "Me", "Same label on another stream."),
    ]

    let speakers = SpeakerIntroductions.named(records).map(\.speaker)

    #expect(speakers == ["Harsha", "Speaker 2", "Harsha", "Me"])
}

@Test func conflictingIntroductionsKeepTheNumberedLabels() {
    let records = [
        record(.system, "Speaker 1", "I am Anjali."),
        record(.system, "Speaker 1", "My name is Priya."),
        record(.system, "Speaker 2", "I am Harsha."),
        record(.system, "Speaker 3", "I'm Harsha."),
        record(.system, nil, "I'm Ravi."),
    ]

    #expect(SpeakerIntroductions.named(records) == records)
}

@Test func aNameOnlyCoversTheConversationItWasSaidIn() {
    let later = Date(timeIntervalSince1970: SpeakerIntroductions.conversationGap + 60)
    let records = [
        record(.system, "Speaker 2", "I'm Anjali."),
        record(.system, "Speaker 2", "See you."),
        TranscriptRecord(
            stream: .system,
            startedAt: later,
            endedAt: later.addingTimeInterval(1),
            speaker: "Speaker 2",
            text: "Hello, new meeting."
        ),
    ]

    let speakers = SpeakerIntroductions.named(records).map(\.speaker)

    #expect(speakers == ["Anjali", "Anjali", "Speaker 2"])
}
