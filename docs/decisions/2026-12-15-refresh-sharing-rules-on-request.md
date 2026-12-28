# Read sharing rules when a client asks for history

A long-running client could keep sharing a window after the user hid its app. Each history request and context copy now reads the app, site and time rules together. The request uses that snapshot for its queries, including search, pins and frames. This adds no timer or idle polling.

The local search page still uses the personal view. Recording controls stay available even if the configuration is invalid. A failed settings read blocks sharing and returns a generic error so a client never sees the contents of the settings file.

A missing file is normal on first launch. If it disappears later, AI apps get no answers until it is back (since December 2026, see [A missing settings file](2026-12-24-a-missing-settings-file.md)). A rule saved and then removed from disk before a reader requests history cannot reach that reader. Removing a timed rule through Recall leaves its past interval protected. The rules do not recall information already sent or in flight.
