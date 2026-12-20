# Offer recovery steps when Recall loses track of the open database

If the database disappears, opening a new one can leave existing media without references. The next media sweep can remove those files. A replaced or temporarily inaccessible database can trigger the same warning.

After the running app detects this change, `MenuState.markDatabaseLost()` keeps Retry off for the rest of the session. The menu opens recovery guidance, and `AppController.retryStartup` checks the current state again before acting on an old menu click. Ordinary startup and first-pause failures still offer Retry.

This safeguard lasts only until the app quits. Preserve the whole data folder before recovery. The change leaves storage and cleanup rules alone. See `FirstSearchCheckTests` for the menu actions and guidance.
