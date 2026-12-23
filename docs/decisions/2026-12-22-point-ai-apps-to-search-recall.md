# Point AI apps to Search Recall instead of recall ui

AI apps were told to suggest `recall ui --at <time>` when someone wants to see a moment. For most new people that fails twice: the download doesn't add `recall` to Terminal, and the page needs the local server, which is off by default.

They now suggest searching the moment's words with **Search Recall…** in the menu. It opens the moment itself and works with the default settings. The exact time is no longer passed on, so common words can show other moments first. `recall ui --at` still works for people who use the search page.
