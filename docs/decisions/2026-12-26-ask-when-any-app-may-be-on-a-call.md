# Ask once when any app may be on a call

**Switched off for now.** It ships in the app but starts only if `asksAboutAnyCall` is true in the app's own preferences when Recall starts. Without that nothing of it runs: no check, no timer, no setting and no text. The other call offers work as before. It adds no table and nothing to `config.json`. **Not for** an app keeps that app's name and ID in the app's own preferences. What it records is ordinary sound and transcript.

Recall knew four kinds of calls. A call in another app, or another website, got no offer and no sound from the other people. Now any app or browser that uses the microphone and plays sound for about 5 seconds gets one question, **Are you on a call?**

## What counts

- One app has to do both. Its helper processes count as the app around them. Safari's sound comes from a system process that other apps use too. macOS says which app each one works for, through a function Apple doesn't document. Without an answer, Recall doesn't ask. If macOS names the wrong app, the question names that app and only its sound is recorded, so the other people are missing. Recall can't notice this.
- Chrome and browsers built like it say when they have a live connection. With it, either the microphone or sound is enough, so joining muted is noticed there.
- No page, title or address is read. So dictation beside a video in the same browser, a voice chat with an assistant or a music program can bring up the question too. A wrong question costs one click or nothing.
- Apps left out of Recall or hidden from AI apps are never asked about.
- Recall asks once per call. It asks again if the call was being recorded or the question was still open when recording stopped in between: the Mac was locked or asleep, Recall was paused, in Call Mode or started again, something was deleted, or macOS took too long to answer. After a restart that also goes for a skipped call. A skipped call stays skipped until it ends or the Mac was away for 10 minutes or more. It counts as ended after 5 seconds without microphone and sound or 10 minutes without the microphone. With a connection it's 10 minutes without both, or 10 seconds without the connection. A question nobody answers for 25 seconds counts as skipped.
- A Teams, Webex or Zoom call that Recall knows goes before a question nobody accepted. An accepted call goes before everything. **Not for** the app turns the question off for it, and Settings can turn it on again.
- Teams, Webex and Zoom keep their own offers if they're switched on. If one of them is set to **Off** by hand, this question leaves it out too. One nobody touched shows **Off** and is asked about. Google Meet keeps its own offer and its yes for each room. If somebody skipped this question and Meet is noticed within a minute of it, both count as one call and Meet's offer doesn't come. Later, or in another room, it does. If its offer is off, this question can still come up for the browser, because no page is read. That also goes for somebody who leaves out `meet.google.com`. The privacy check still ends the sound when it sees that site.

## Nothing without the click

Asking records nothing. **Record It** covers this app until this call ends. The other checks stay: the approval is renewed about once a second, a pause or a lock ends it, and the privacy check for sound runs as before. A browser's sound is added only if the settings record private windows. Otherwise the question says that only the microphone is used.

## When a call ends

- In Chrome and browsers built like it, the call goes on with a closed microphone while the connection is there, for up to 2 hours if the browser goes on playing sound, or 30 minutes if microphone and sound were both off for 5 seconds. After such a break, a microphone that opens again after 2 minutes or longer brings a new question, because it could be another call. Without a break it's the same call. Any tab's connection counts. When it's gone for 2 seconds, the call is over, also if a video goes on playing or the microphone stays open.
- Many other apps and Safari have no such sign. The call goes on for up to 2 minutes without the microphone, and ends after 5 seconds without microphone and sound, or after 5 minutes without any sound.
- A call Recall is recording also ends when a Teams, Webex or Zoom it knows takes the microphone and the recorded app has let go of it.
- A microphone that stays open after such a call is not a new call until there's a new connection.

## Limits

- Joining muted in other apps: if the app doesn't open the microphone, Recall doesn't ask until somebody unmutes.
- An app that lets go of the microphone when muted, and has no connection sign, ends its notes after 2 minutes. Recall asks again after unmuting.
- After hanging up in such an app, sound it goes on playing can be recorded for up to 2 minutes. **Stop Meeting Notes** ends it at once.
- FaceTime and calls from an iPhone run in a system process, so Recall doesn't ask about them. Apps without a Dock icon are left out too.
- A site that is never recorded is heard if it plays in a background tab of the browser on the call.
- If several apps are on a call, the accepted one stays. While another app holds the microphone, Recall still can't confirm a Teams, Webex or Zoom call, as before.
- Two calls in one browser count as one if the next starts within 2 seconds, or if another tab keeps a connection and either the sound never stops for 5 seconds or the microphone opens again within 2 minutes. An answer then covers both. In other apps that's 5 seconds, or 2 minutes if the app goes on playing sound in between.
- The first seconds before the click have only the microphone.
- No real call has been tried.

See `AnyCall.swift` and `AnyCallTests.swift`.
