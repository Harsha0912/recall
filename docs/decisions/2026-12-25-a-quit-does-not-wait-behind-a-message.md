# A quit doesn't wait behind a message that opens in the same moment

December 25, 2026

`RunLoopCall` opens messages such as "Deletion result", and `recall quit` quits through it too. macOS runs everything asked for in one turn of the main run loop as one batch. If a message came first in the batch, everything behind it waited until someone closed it, also the quit.

`RunLoopCall` now has its own way to quit, `RunLoopCall.quit`, and remembers the quits that are still waiting. Just before it opens a message or does anything else that isn't a quit, it asks macOS for those quits again. An open message runs the main loop itself, so the quit goes through while it is open.

- **Only a quit passes a message.** Everything else in the same turn waits as before: a second message, and an update that asks Recall to quit.
- **The quit also passes what came before it in that turn and waits behind the message.** A change to an app hidden from AI apps can be there, waiting for the look at the history before it's saved. Recall can then quit without saving that change. That takes a message, the change and the quit in one turn. A second message in that turn isn't shown either. Both already happened when the quit came a moment later.
- **Two quits in one turn, or an update that asks first:** the second waits for the first. While `terminate` waits, a second one would quit at once and skip saving.
- **If the quit comes first,** what is behind it in the same turn still waits until the quit is over. A message asked for later, while Recall is quitting, can open, as before.
- **Two messages did the same without `RunLoopCall`:** the one after a change to the never recorded apps and the question about apps hidden from AI apps. They now go through it.
- **The quit after the question about uncopied meeting notes** uses `RunLoopCall.quit` too.

`RunLoopCallTests` covers these orders without a window. Whether macOS lets Recall quit while a message is open can only be seen in the running app.
