# Number voices without guessing who owns the microphone

This changes how Recall labels the first voice on the microphone under "2026-11-29: Speaker names come from two passes" in `DECISIONS.md`. A guest can speak first or offer to do something. Calling that voice "Me" can put the guest's promise in someone else's name.

`SpeakerLabels.swift` numbers matched groups separately on each stream, starting at "Speaker 1". Without a match the words stay searchable and the speaker stays unset. A later offline match can supply a number. `SpeakerRelabel.swift` keeps explicit names out of that process. `SpeechStretch.swift` checks the rows saved for the stretch so an overlapping file cannot rename earlier speech. `FileTranscriber.swift` returns only the rows from that import.

Two lines can overlap in time. If one has no speaker turn of its own, it can pick up a label just by overlapping the next line. `SpeakerAssignment.swift` ignores a partial match when another line covers all of that overlap and more of the same turn. A turn can still label both lines if each has its own portion or if the turn covers both lines in full.

Existing labels stay in place, including old guesses. Searching for "Me" as a speaker still finds those labels and misses the recorder's new speech. To find microphone speech, use `get_transcript` with `micOnly=true`. Neither a number nor the audio source establishes who spoke.

See `SpeakerLabelTests.swift`, `SpeakerRelabelTests.swift`, `CatchUpTests.swift`, `StreamFailureStatusTests.swift`, `WordsBeforeRelabelTests.swift`, `FileTranscriberTests.swift` and `MicrophoneCheckTests.swift`. The [meeting lab](../meeting-lab.md) still counts missed self labels. Numbering voices cannot pass an identity test on its own.
