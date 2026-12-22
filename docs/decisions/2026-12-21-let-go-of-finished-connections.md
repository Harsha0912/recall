# Let go of a client that stops reading its reply

Recall gives a client 10 seconds to send its request and 120 seconds to get an answer. It had no limit on how long the client took to read that answer. A client that asked for something and then stopped reading kept its connection, its reply and its file handle until it closed. While it waited, Recall also counted it as an active request, so an update that was ready to install kept waiting too.

Recall now gives a client 120 seconds to read its reply. After that it drops the connection. The same limit covers the local server and remote access.

## Why

120 seconds matches the time Recall already allows for an answer. A reply is normally small and read at once. The largest replies are full-size screen images, which only a client on the same Mac can ask for. A 20 MB image needs about 170 KB a second to finish in time. The images remote access sends are under 1 MB together and need about 7 KB a second.

## What it costs

A client that is still reading after 120 seconds gets a cut-off reply and has to ask again. The reply says how long it should be, so the client can tell that it is incomplete. When Recall is still sending screen images to an AI app after 30 seconds, it already marks them as unconfirmed. Dropping the connection does not change that.

## Related repair

Each connection also kept itself in memory after it finished, along with the request it had read and the reply it had sent. An AI app that asked often made Recall's memory grow until it quit. The timer that enforces these limits no longer keeps a finished connection alive.

See `HTTPConnection`, `HTTPTimeouts` and `Tests/RecallServerTests/ConnectionReleaseTests.swift`.
