# Show a speaker by the name they introduced themselves with

On the microphone "Me" is the first voice heard, not the user, and other voices are only numbered. When a speaker says "I am Anjali", "I'm Anjali", "my name is Anjali" or "this is Anjali", the printed transcript now shows that speaker as "Anjali" in place of "Me" or "Speaker N".

## What counts as an introduction

`SpeakerIntroductions.name(in:)` looks for one of those four phrases at the start of a sentence or after a comma, optionally after "hi", "hello", "yeah", "so" and similar. The next word must be one capitalized word of 2 to 20 letters and must not be followed by more letters or an apostrophe. A short list of words that are not names ("Sure", "Monday", "Going" and so on) is rejected. "I am going", "I'm sure", "this is Monday" and "and this is Harsha, my brother" do not count.

## When a name is used

`SpeakerIntroductions.named(_:)` renames a speaker label on one stream within one conversation. A conversation ends at a gap of 10 minutes with no speech, because labels start over when the app restarts and "Speaker 2" in another meeting may be someone else. It fails closed: a speaker who gives two different names, or a name two speakers give, keeps the numbered label. Rows with no speaker are left alone.

## Where it applies

Only when transcripts are printed: `TranscriptFormatter.text`, `fileText` and `json` for records, which `recall transcript` and `recall transcribe` use. Nothing new is stored. The name comes from transcript text that is already saved, and the stored label does not change, so `--speaker Me` still filters by the stored label. Search hits, the MCP server and the app still show the stored label.

## Cost and what comes next

A wrong guess only changes a printed label, and the patterns are narrow, so some real introductions are missed ("and I am Anjali", lowercase names, two-word names). Making "Me" reliable needs the user's enrolled voice, which is a separate change.

Read `Sources/RecallAudio/SpeakerIntroductions.swift` and `Tests/RecallAudioTests/SpeakerIntroductionTests.swift`.
