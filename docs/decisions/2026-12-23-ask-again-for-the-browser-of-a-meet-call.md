# Ask again for the browser of a Google Meet call

December 23, 2026

To recognize a Google Meet call, Recall first asks macOS for all running apps with the browser's ID. On macOS 26.2 that list can be empty for a moment while another program starts or quits, although the browser is running. One empty list was enough to end the Meet notes, or to miss that a muted call in Safari was still on.

**Measured** on one real Mac, with Finder as the app, 240 seconds each: with a small helper program that started and quit 1,398 times, the list was empty 1,119 of 585,671 times. Without the helper it was never empty in 633,719 questions.

**Now**, if the list is empty but the list of all running apps still has the browser, Recall asks up to five more times, 3 milliseconds apart. From the first empty list on, the program that uses the sound must keep its ID, its path and its start time. The repeated list must also have as many copies of the browser as the list of all apps, so half a list normally doesn't count. Which browser has the call still comes only from the list with the browser's ID.

These still count at once, as before: a first list with any app in it, and a browser that isn't in either list. Two open copies of Safari, or a Chrome that isn't the source of the sound, still don't count as the call's browser.

If Recall asks again, the log says one of the same three fixed sentences as in [Ask again when macOS doesn't know the call app](2026-12-23-ask-again-when-macos-does-not-know-the-call-app.md). It names no browser.

**Not proven**

- That five tries are always enough for this list. The longest time without an answer was measured only for the question about one app.
- That it helps when the program that starts or quits is a second copy of the same browser. The list of all apps can be out of date then, and the notes can still end, as before.
- That it helps in the real app or in a real Google Meet call. It hasn't been tried there.
