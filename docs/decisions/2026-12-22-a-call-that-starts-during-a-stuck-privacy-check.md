# A call that starts during a stuck privacy check

December 22, 2026

Recall runs one privacy check of the listed apps and windows at a time. If a check doesn't answer, another can't start until it ends. Before this change, a call that began in that time lost its approval at the first refused start, so its sound was never recorded, even after the old check ended.

Now Recall keeps trying while the call is still approved. This applies only when a start is refused because an older check is still running.

- **Nothing is recorded while it waits.** Every try that gets through runs its own new privacy check, and Recall keeps only sound from after that check began.
- **The approval is the call's own.** Waiting doesn't extend it. It still needs the meeting check to confirm the same app about once a second, and it still ends 2.5 seconds after the last confirmation. Since December 23, [an unclear moment](2026-12-23-keep-a-calls-sound-through-an-unclear-moment.md) in a Teams, Webex or Zoom call can extend it, to less than 7.5 seconds after the last confirmation.
- **Privacy stops still win.** A pause, Stop, sleep, quit, missing permission, or the app closing ends the approval, so no later try can start. Every start for a call now looks for a saved pause first, even one the recorder hasn't been told about yet. A lock ends the approval too, even if the Mac is unlocked before the next try. An excluded app or a private window is caught by the new check.
- **The menu says it's waiting** to record the app's sound, with the usual warning, instead of saying it's recording.
- **The review says it's incomplete,** because the start of the call was missed.

A check that fails or times out on the call's own try still ends the approval, as before. Call Mode still waits longer after each failed try.

The tests use scripted calls and generated sound.
