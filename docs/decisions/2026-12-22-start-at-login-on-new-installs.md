# Start at login on new installs

Recall used to stay closed after a restart unless someone had turned on "Start Recall when I log in". People could lose days of history without noticing.

A new install now turns it on at its first launch. The switch stays in the welcome window, so it can be turned off before recording starts. Recall still starts paused.

A Mac that already has Recall keeps its setting. A launch counts as new only when neither the data folder nor the old `~/Recall` location has a welcome record, recording state, database, settings file or media. Recall saves its first pause at that same launch, so this can't happen twice, even if macOS reopens Recall during setup. If that pause can't be saved, or a file can't be checked, the setting is left alone. Test copies never change it.

Recall doesn't open System Settings by itself when macOS wants approval. The welcome window says so instead.
