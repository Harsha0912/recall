# Say when there are two copies of Recall

The download window's shortcut goes to the main Applications folder. The source installer uses the Applications folder in the home folder. Someone who moves from one to the other can end up with two. Then the old copy may open at login, and only the copy that's open gets updates.

Recall now looks in those two folders when it starts and every five minutes. If it finds another Recall, the menu shows **Two Copies of Recall…**. Clicking it names both places, says which one is newer if that's certain, and can show both in Finder. The line goes away by itself once one copy is gone.

- **No alert at launch.** Nothing is broken at that moment, and an alert could cover a call.
- **Recall never removes a copy itself.** It could pick the wrong one.
- **"Newer" needs proof.** Both copies must say which history format they use, and a copy with an older format is never called newer, because it couldn't open the history. Otherwise Recall says it can't tell.
- **A copy opened from elsewhere,** such as a build folder, never leads to removing the installed one.
- **The message opens in front** and gives the keyboard back afterwards, unless it opens Finder.
- **It doesn't search the disk.** A copy anywhere else isn't found, unless that's the one that's open.
- **Test copies stay quiet,** because they run next to an installed Recall on purpose.
