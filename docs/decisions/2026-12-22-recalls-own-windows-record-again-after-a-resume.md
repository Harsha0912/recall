# Recall's own windows record again after a resume

Recording of Recall's own windows hears about a pause in two ways: from the app itself, and together with the other recorders. The app could only turn it off. After a resume, an app that still showed the old pause turned it off again, and it stayed off until another switch changed.

- The two answers are kept apart. Recall's own windows are recorded only when neither says stop.
- When the recorders hear about a resume first, the app's stop ends too, but only if the saved pause is really over and the app hasn't said anything newer.
- Before the app's pause counts, the saved pause is read. If Recall is no longer paused, the app is behind and its pause is ignored. Its choice of when to record these windows still applies. A pause that couldn't be saved, or switches that can't be read, still count as paused.
- Reading the saved pause also tells the other recorders about a pause they haven't noticed yet, as it does everywhere else. When the switches can't be read there is nothing to pass on, and each recorder finds that out itself.
- The saved pause is still checked before anything is saved or drawn. A pause from outside the app can take up to about 0.75 seconds to be noticed, as before.
