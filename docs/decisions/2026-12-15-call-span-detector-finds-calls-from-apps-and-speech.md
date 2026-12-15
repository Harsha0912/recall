# Find call spans from call apps and transcript times

Meetings as objects (rank 24 in the feature ideas) needs to know when a call happened, so "what did we decide on the 2pm call?" can be answered. This first step is `CallSpanDetector.spans(moments:transcripts:)` in `Sources/RecallKit/CallSpanDetector.swift`. It is pure: the caller passes in moments and transcript rows, and it returns spans. It writes nothing, adds no table, and never turns call mode on.

## What we chose

- Call evidence comes from moments. The Zoom, Teams and FaceTime apps count by bundle ID. In a browser, a Google Meet room (a path with a dash), a Zoom `/j/` or `/wc/` link, and any Teams web page count. Other pages on those sites do not.
- Transcript times on either stream count toward a span and extend it only when the piece starts within five minutes of the last time a call app was seen, not of the span's end. Speech keeps extending the end, so measuring from the end would let a long run of talking (a podcast, a video) stretch a span forever. Speech with no call app near it is ignored, so a video playing in a browser does not become a call.
- Time in other apps during a call is bridged when talking carries on without a five minute pause and the same call app is seen again. That speech is held aside and only added to the span when the call app comes back; if it never does, the span ends at the last speech that started within five minutes of the last sighting.
- A span needs at least 30 seconds of speech. An app left open with no one talking, like Teams used for chat, is not a call. This means no spans are found while audio capture is off.
- A moment from another call platform does not close the span by itself, so glancing at Teams chat during a Zoom call keeps one Zoom span. The other platform takes over only when its moments last at least five minutes without the first platform being seen again, or when the first platform has not been seen for more than five minutes. The new span then starts at the other platform's first moment, the old span's end is cut back to that start so spans never overlap, and the speech heard since then moves to the new span.
- Speech seconds are the sum of transcript lengths. Mic and system lines that overlap are both counted, so this is a "was there talking" signal, not a talk-time measure.

## What it costs

- Speech that starts before the first call-app moment does not pull the start earlier. A call joined from a calendar link while another app is in front may start a little late.
- System audio from another source within five minutes of a call app can stretch a span. A 30 second floor keeps short noise out, but it is not a filter for music.
- A short call on a second platform that starts within five minutes of the first call and whose app is in front for less than five minutes is folded into the first span.
- If the call app is never seen again after a long stretch in other apps, the talking in that stretch is dropped from the span, so a call run from the background mostly shows as its first minutes.
- The thresholds have not been checked against real calls on the test Mac yet.

## Where to look

- `Sources/RecallKit/CallSpanDetector.swift`
- `Tests/RecallKitTests/CallSpanDetectorTests.swift`
