# Suggest speaker names in plain text transcripts

A speaker label describes a voice on one audio stream. It cannot establish identity. After a direct introduction such as "My name is Maya", `TranscriptFormatter.text` and `fileText` can show "Speaker 2 (possibly Maya)".

## Which introductions count

`SpeakerIntroductions.name(in:)` accepts a single capitalized name after "my name is", with an optional greeting. The whole segment must match. Phrases such as "I'm Canadian" and quoted introductions can describe something other than the speaker's name. The narrow pattern misses some real introductions, including lowercase and multiword names.

## When to show the suggestion

The suggestion starts at the introduction and applies to the same stream and speaker label. Five minutes of silence separates groups. Conflicting names for one label or the same name on multiple voices suppress the suggestion for that group. Unknown labels keep their original text. Labels can repeat across restarts, so the suggestion remains tentative.

## Where it applies

Only plain text from `recall transcript` and `recall transcribe` shows suggestions. JSON, search hits, MCP responses, and the app keep the stored label. The `--speaker` filter still uses that label.
