# Pause works in the menu while a Recall message is open

Before this change, choosing Pause Recording or Pause For in the menu did nothing while one of Recall's messages was open, and recording went on. The pause keys did work.

While such a message waits for an answer, macOS drops a menu choice unless its target says it works then. The menu's target didn't say so, so every choice looked available and did nothing.

- Pause Recording, both Pause For choices and Resume Recording now work while a message is open.
- Everything else looks unavailable until the message is closed. Quitting, deleting or opening a window behind an open question could answer the wrong one. A line under the status says to close the message, because it can sit behind other windows.
- A menu that was already open when the message appeared doesn't redraw. Its other choices still look available, but only the pause choices run. Choosing another one asks macOS to bring the message to the front.
- After some messages, such as "Deletion result", the menu can say "Pausing…" until the message is closed. The recorders watch the saved switches themselves, so they stop without waiting for it.
- A pause that can't be saved still says so, with its own message.

A test copy on macOS 26.2 with made-up data paused and resumed behind several messages, and from a menu that was already open. Not proven there: that a covered message really comes to the front. A real mouse click, real recordings and macOS 27 weren't tried.

See `MenuBehindMessageTests`.
