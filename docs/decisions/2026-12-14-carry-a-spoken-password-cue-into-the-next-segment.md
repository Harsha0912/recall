# Carry a spoken password cue into the next transcript segment

`TranscriptSegmentBuilder` cuts speech at a pause of 0.6 s or a sentence end. People pause right before they read out a secret, so "my password is" often lands in one segment and the value in the next. The redactor saw each segment alone and kept the value.

`TranscriptRedactor.redact(_:startingAt:after:)` now redacts each segment together with the last 8 words of the segment before it on the same stream, when the two are at most 10 s apart. It trims a sentence end (`.`, `,`, `!`, `?`, `…`) off those words, because the engine often writes "my password is." It then cuts the earlier words back off and redacts the rest once more on its own, so the segment never keeps less masking than it would alone. If a mask spans the join, such as a card number split across the two segments, the segment is redacted alone, as before.

We reuse the existing rules instead of adding a list of spoken cues. Whatever the screen redactor treats as a cue ("password is", "passcode is", "password:" and so on) now works across a pause too. The worker keeps only the last eight words of the masked result, capped at 256 characters, and the segment end time. The next segment replaces this context. The ten-second limit controls when the worker uses it.

The cost: a cue answered by something that is not a secret, such as "what my password is? No idea.", masks "No". The redactor already masks a little too much in the same way within one segment.

Limits:

- There is no rule for "PIN" or "security code", so "my PIN is" followed by digits stays unmasked, in one segment or two.
- Only the next segment is checked. A value split over three segments keeps its later parts.
- Transcripts saved before this change are not masked again. The MCP answer masking redacts each segment alone, so it does not catch the split case either.

See `TranscriptRedactor.swift`, `ChunkTranscriber.swift`, `StreamWorker.swift`, the next-segment tests in `TranscriptTextTests.swift` and `aPasswordSpokenInTheNextChunkIsMasked` in `TranscriptionPipelineTests.swift`.
