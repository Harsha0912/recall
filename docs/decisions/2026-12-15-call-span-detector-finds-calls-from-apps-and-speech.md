# Find call spans from call apps and transcript times

Meetings as objects (rank 24 in the feature ideas) needs to know when a call happened, so "what did we decide on the 2pm call?" can be answered. This first step is `CallSpanDetector.spans(moments:transcripts:)` in `Sources/RecallKit/CallSpanDetector.swift`. It is pure: the caller passes in moments and transcript rows, and it returns spans. It writes nothing, adds no table, and never turns call mode on.

## What we chose

- Call evidence comes from moments. The Zoom, Teams and FaceTime apps count by bundle ID. In a browser, a Google Meet room (a path with a dash), a Zoom `/j/` or `/wc/` link, and any Teams web page count. Other pages on those sites do not.
- Transcript times on either stream extend a span and bridge time spent in other apps, as long as each piece starts within five minutes of the span's end. Speech with no call app near it is ignored, so a video playing in a browser does not become a call.
- A span needs at least 30 seconds of speech. An app left open with no one talking, like Teams used for chat, is not a call. This means no spans are found while audio capture is off.
- A call on another platform closes the current span and starts a new one.
- Speech seconds are the sum of transcript lengths. Mic and system lines that overlap are both counted, so this is a "was there talking" signal, not a talk-time measure.

## What it costs

- Speech that starts before the first call-app moment does not pull the start earlier. A call joined from a calendar link while another app is in front may start a little late.
- System audio from another source within five minutes of a call app can stretch a span. A 30 second floor keeps short noise out, but it is not a filter for music.
- The thresholds have not been checked against real calls on the test Mac yet.

## Where to look

- `Sources/RecallKit/CallSpanDetector.swift`
- `Tests/RecallKitTests/CallSpanDetectorTests.swift`
