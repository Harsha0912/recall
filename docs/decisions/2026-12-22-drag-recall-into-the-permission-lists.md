# Drag Recall into the permission lists

Turning on Accessibility or Screen & System Audio Recording used to raise macOS's question and open System Settings at the same time. In a trial install, that led to pressing **+** and searching for Recall, where two copies showed up.

Recall now opens the right list and shows a small panel under it with the running copy as a tile to drag. The welcome window, the Recall menu and Settings no longer raise macOS's question for these two. The microphone still uses macOS's own question.

- The lists accept a dragged app: on macOS 26.6 the Screen & System Audio Recording list lit up with a green plus for an app held over it from another app's panel. Dropping one there was not tried, and neither were macOS 14 and 15. If the list refuses the drop, the panel switches to the exact clicks for **+**. It does the same when Accessibility is still off 20 seconds after a drop, not counting time spent on a macOS question. Screen & System Audio Recording has no such limit, because macOS may report that access only after Recall restarts. There the panel keeps asking to check the switch and offers the clicks behind a button.
- The panel finds the System Settings window through the public window list, which needs no permission for positions. It checks only while it's open.
- It goes under, beside or above the window. When nothing fits, it covers part of the sidebar and never the lists. It hides while it would cover a macOS question or file window, while another app is in front, and over Recall's own windows while Recall is in front. It ends by itself after five minutes in the background or fifteen minutes in all, when setup is closed, when Recall quits, and when Recall opens another page of System Settings. It can't tell when someone opens another page by hand, because page names need screen access. Its text always names the permission it's for.
- It never says access is on. It goes away when macOS reports that it is.
- If a switch is on but access is still missing, the panel says to remove Recall from the list and add it again. The entry can belong to a copy with an older signature. In a trial on macOS 26.2, turning the switch off and on did not help and removing it did.
- A copy that runs from a disk image or a quarantine folder gets no tile, only directions to move it to Applications.

## Coming back after Quit & Reopen

macOS offers to quit and reopen Recall after screen access is turned on. Recall then comes back in front, at the permission step, and lists what is on and what is left. It saves nothing new for this. The status file from the previous run already says whether screen access was on and when that was written. The window comes back only if System Settings is open, access has changed since that status, it was written within five minutes, and the start is not a login. While setup is unfinished, an unchanged status counts too, in case the previous run noticed the change before it quit.

The same clicks for **+** are in the welcome window and in Settings, because the panel can't be reached with the keyboard.
