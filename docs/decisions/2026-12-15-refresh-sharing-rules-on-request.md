# Read sharing rules when a client asks for history

A long-running client could keep sharing a window after the user hid its app. Each history request and context copy now reads both hide lists together. The request uses that snapshot for its queries, including search, pins and frames. This adds no timer or idle polling.

The local search page still uses the personal view. Recording controls stay available even if the configuration is invalid. A failed settings read blocks sharing and returns a generic error so a client never sees the contents of the settings file.

A missing file is normal on first launch. If it disappears later, each running reader keeps its last valid rules in memory. Save empty lists to clear them explicitly. The rules do not recall information already sent or in flight.
