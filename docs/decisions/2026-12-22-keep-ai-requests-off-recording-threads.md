# Keep AI requests off the threads recording uses

The local server and Remote MCP run inside the app. Their requests used to run on Swift's shared threads, about one for each core, which recording also needs. With as many long questions as cores, Recall stopped looking at the screen until one finished.

- On macOS 15 and later, requests from both links run on their own threads. Questions run at a lower priority than everything else there, so a busy Mac still answers health checks and control requests. Decrypting a video for `/v1/frame` still uses a shared thread, so those requests have their own line there, with one fewer turn than big questions.
- Questions also take turns. At most half as many big questions as there are cores run at once, and as many small ones as there are cores. Without their own threads, small questions get one fewer turn than big ones, and `/v1/frame` waits in their line. There is always at least one of each. Small questions have their own line, so they don't wait behind big ones. Searches and `ask` can wait for the search model, unless their mode is `keyword`, so where more than one big question may run, they leave one turn for the others. On macOS 14, which can't give requests their own threads, the turns are what keeps a thread free. With only two cores, one big and one small question can still use both.
- Health checks, control requests, greetings and the MCP image tools never wait for a turn. The image tools still run on the questions' threads. An MCP image can wait for a person's approval, so it must not hold one.
- A question with a wrong host, origin or key is refused before the line, so it doesn't wait or take a turn. The same check runs again after the wait.
- The wait comes before the request is handled. Access and hidden apps and sites are read after it, so a change made while a question waits counts.
- When an AI app closes its connection, its question leaves the line or stops at the next point where it can. A client that closes only its sending side counts as gone. A search that is waiting for the search model keeps its turn until the model answers. Starting the model can take minutes. On a Mac with two or three cores there is one turn, so other big questions wait that long too, or get "busy".
- A question that waits or runs for more than 120 seconds gets the same "busy" answer as before, and its work is now cancelled.

A single long database read still holds the connection it shares with saving, whichever thread it runs on. Requests that aren't sent through these two links, such as `recall mcp`, don't take turns.
