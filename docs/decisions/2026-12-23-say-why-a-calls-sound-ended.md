# Say why a call's sound ended

December 23, 2026

Meeting notes could lose the others in a call without a trace, so nobody could tell why. Now Recall writes one line to macOS's log when a call's sound ends: `call sound ended:` and one word. After `unclear`, it now also [names the reading](2026-12-23-say-which-reading-was-unclear.md).

| Word | What happened |
|---|---|
| `over` | The call ended |
| `unclear` | Recall was no longer sure about the call, for example because another program used the microphone. A call that is just ending can also look like this |
| `late` | A check took too long or came too late |
| `paused` | Recall was paused or quit, the Mac was locked or asleep, Call Mode was turned on, or history was deleted |
| `stopped` | The person stopped the notes |
| `settings` | The person changed the call app's setting in Recall |
| `refused` | Recall may no longer record the app's sound, or recording it failed |

The line never names an app, a meeting or a person. `unclear` doesn't say which program was the cause, because the check doesn't pass that on.
