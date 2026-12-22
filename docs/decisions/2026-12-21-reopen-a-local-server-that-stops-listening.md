# Reopen the local server when its listener stops

`HTTPListener` heard about a failure only while it was starting. Once the port was open, a failure from macOS closed the listener and told nobody. `LocalServer` went on saying "listening on 127.0.0.1:4646" while every AI app was refused, until sleep, a restart or the switch in Settings.

What we chose:

- **A failure after the start is passed on.** `HTTPServer` forgets the closed listener, so it offers no search page link, and `LocalServer` says "stopped listening on port N, trying again in 2 s".
- **It uses the retry it already had.** The waits are 2, 4, 8 and so on up to 60 seconds. A listener that keeps failing waits longer each time. One that ran for a minute starts again at 2.
- **Only the current listener counts.** A failure from an older listener, or one that arrives after a stop or after the server was turned off, changes nothing.
- **A failure in the instant before status is written is caught too,** so status never says "listening" for a listener that is already gone.

macOS was never seen doing this to a running listener. A probe that used up every file handle left it running, and its socket could not be reached to break it. The tests hand the real listener the failure event that Network.framework documents. The cost is a little more state in `LocalServer`.

`recall server` in a terminal still does not reopen its listener. It says "Listening on" once, when it starts, and would stay running with nothing listening.

Code: `Sources/RecallServer/LocalServer.swift`, `Sources/RecallServer/HTTPServer.swift`, `Sources/RecallServer/HTTP/HTTPListener.swift`. Tests: `Tests/RecallServerTests/ListenerRecoveryTests.swift`.
