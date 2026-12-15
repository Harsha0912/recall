import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

@Test(arguments: [
    ("My name is Maya.", "Maya"),
    ("Hi, my name is Maya!", "Maya"),
    ("Hello everyone, my name is Jordan.", "Jordan"),
    ("My name is Priya", "Priya"),
])
func aSelfIntroductionGivesTheName(text: String, name: String) {
    #expect(SpeakerIntroductions.name(in: text) == name)
}

@Test(arguments: [
    "I'm Canadian.",
    "I am Maya.",
    "He said, my name is Maya.",
    "My name is Priya. My name is Joan.",
    "My name is Alex Smith.",
    "I am going to share my screen.",
    "I'm sure that works.",
    "This is Monday's plan.",
    "This is Monday.",
    "I'm Sorry, say that again.",
    "And this is Jordan, my brother.",
    "This is Priya, she joins us today.",
    "Hi, this is Jordan speaking.",
    "I'm Maya's brother.",
    "my name is maya",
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
        record(.mic, "Me", "Hi, my name is Jordan."),
        record(.mic, "Speaker 2", "Hello."),
        record(.mic, "Me", "Let's start."),
        record(.system, "Me", "Same label on another stream."),
    ]

    let speakers = SpeakerIntroductions.named(records).map(\.speaker)

    #expect(
        speakers == [
            "Me (possibly Jordan)", "Speaker 2", "Me (possibly Jordan)", "Me",
        ]
    )
}

@Test func conflictingIntroductionsKeepTheNumberedLabels() {
    let records = [
        record(.system, "Speaker 1", "My name is Maya."),
        record(.system, "Speaker 1", "My name is Priya."),
        record(.system, "Speaker 2", "My name is Jordan."),
        record(.system, "Speaker 3", "My name is Jordan."),
        record(.system, nil, "My name is Ravi."),
        record(.system, "Unknown", "My name is Sam."),
    ]

    #expect(SpeakerIntroductions.named(records) == records)
}

@Test func aNameOnlyCoversTheConversationItWasSaidIn() {
    let later = Date(timeIntervalSince1970: 301)
    let records = [
        record(.system, "Speaker 2", "My name is Maya."),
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

    #expect(
        speakers == [
            "Speaker 2 (possibly Maya)", "Speaker 2 (possibly Maya)", "Speaker 2",
        ]
    )
}

@Test func anIntroductionDoesNotRelabelEarlierSpeechInAnUnsortedTranscript() {
    let intro = record(.system, "Speaker 1", "My name is Alex.")
    let earlier = TranscriptRecord(
        stream: .system,
        startedAt: intro.startedAt.addingTimeInterval(-5),
        endedAt: intro.startedAt,
        speaker: "Speaker 1",
        text: "Good morning."
    )
    let speakers = SpeakerIntroductions.named([intro, earlier]).map(\.speaker)
    #expect(speakers == ["Speaker 1 (possibly Alex)", "Speaker 1"])
}
