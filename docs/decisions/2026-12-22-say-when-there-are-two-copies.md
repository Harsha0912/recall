# Say when there are two copies of Recall

The download window's shortcut goes to the main Applications folder. The source installer uses the Applications folder in the home folder. Someone who moves from one to the other can end up with two. Then the old copy may open at login, and Recall's own updates reach only the copy that's open.

Recall looks for `Recall.app` in those two folders when it starts and every minute. If it finds another one, the menu shows **Two Copies of Recall…**. Clicking it names both places and can show both in Finder. Once one copy is gone, the line goes away by itself within about a minute. Until then, a click can still say there are two.

- **It gives no advice** on which copy to open or remove. The check only reads the app ID in the other copy and that it has a version, not who signed it, whether it's complete or whether it can open the current history. Advice needs those checks first.
- **No alert at launch.** Nothing is broken at that moment, and an alert could cover a call.
- **Recall never removes a copy itself.** It could pick the wrong one.
- **The folders are read in the background,** so looking can't freeze Recall when a network folder doesn't answer. Then the line may be missing or out of date.
- **The message opens in front** and gives the keyboard back afterwards, unless it opens Finder.
- **It doesn't search the disk.** A copy in another place, or with another name such as `Recall 2.app`, isn't found, unless that's the one that's open.
- **Test copies stay quiet,** because they run next to an installed Recall on purpose.
