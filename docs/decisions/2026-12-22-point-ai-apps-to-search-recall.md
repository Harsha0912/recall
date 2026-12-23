# Don't send people of AI apps to Terminal

AI apps were told to suggest `recall ui --at <time>` when someone wants to see a moment. For most new people that fails twice: the download doesn't add `recall` to Terminal, and the page needs the local server, which is off by default.

They now suggest searching the moment's words with **Search Recall…** in the menu. It opens the moment itself and works with the default settings. The exact time is no longer passed on, so common words can show other moments first. `recall ui --at` still works for people who use the search page.

Two notes under search results asked for `recall index run`, before the search model is downloaded and before anything is indexed. The app does both by itself, so the notes now say to keep it open.

A test reads the instructions, the tool list, every tool's answer without a history and these notes. It fails if one of them asks for a `recall` command.
