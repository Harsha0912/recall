# Ask again when macOS doesn't know the call app

December 23, 2026

To check a call, Recall asks macOS which app a process belongs to. On macOS 26.2 that question sometimes gets no answer while another app starts or quits, although the app is still running. One missing answer was enough to end the others' sound.

**Measured** on a real Mac, 240 seconds each: with a small helper program starting again and again, 681 of 650,386 questions about a running app got no answer. Without the helper, none of 660,067.

A second measurement asked about once a millisecond on the main thread, while the helper started and quit 1,398 times. 370 of 238,804 questions got no answer. Asking again found the app every time: 348 times after one more question, 22 times after two. The slowest took 8.7 milliseconds. Both used one Mac, with Finder as the app.

**Now**, if there is no answer but the process is still there, Recall asks up to five more times, 3 milliseconds apart. It uses only an answer from macOS. From the first missing answer on, the process must keep its ID, its path and its start time. If it doesn't, the check fails, as before. An app with another ID, or one that macOS says has quit, still ends the call.

In the call check, three places look up an app by its process, and all three now ask again: is the call app running, which browser has the Meet call, and which Zoom app has the call.

After a missing answer, the log says `call app:` and one of three fixed sentences: asking again helped, the process was gone or changed, or macOS never answered. It names no app. After a normal hang-up or quit, Recall often has no reason to ask, so no such line appears.

**What this doesn't cover**

- Google Meet is first looked up in a list of apps with the browser's ID. That is a separate change: [Ask again for the browser of a Google Meet call](2026-12-23-ask-again-for-the-browser-of-a-meet-call.md).
- The list of all running apps and the list of apps that can be recorded are other questions, and this change leaves them alone.

**Not proven**

- That a missing answer ended the sound in the made-up call that led to this. A helper had quit one millisecond before, but the log didn't name the step.
- That five tries are enough on every Mac.
- That it helps in the real app. It hasn't been tried there.
