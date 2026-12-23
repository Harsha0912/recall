# Delete the page that was open when the range began

Delete Recent removes what was on screen in the last minutes. Recall saves a page when its text first appears or changes, and writes nothing while it stays the same. So the page that was open when the range began can have been saved before it. Delete Recent finds and removes that page too.

A delete cannot be undone, so it must also not take a page that had already been closed. Saved history cannot tell the two apart.

## What we chose

**The app remembers which record was in front, in memory only.** `FrontPages` notes the record ID and time at each read of the screen, and when Recall stopped looking because it was paused, locked, asleep or quit. It holds up to 8 days, contains no text and is never written to disk.

Delete Recent asks it about the moment the range began:

| When the range began | What happens to the page |
|---|---|
| The page was in front | It goes |
| Recall was paused, locked, asleep or quit, or another window was in front, and the same page was on screen again during the range | It goes |
| The same, but the page was not seen again | It stays |
| The screen reader gave no answer: the window could not be read, access was missing, a read got stuck, also right after a pause, or a read was dropped because a switch changed | It stays unless it was seen again, and the result says so |
| Before Recall last started, so nobody knows | It stays, and the result says so |

"The page" is the last one this run of Recall saw before the range, not the newest one left in the database. Otherwise each repeated delete could take one more page.

A page that was saved before the range and changed during it was open when it began. It goes without asking `FrontPages`, also from the command.

`recall delete` runs in another process and never knows, so it keeps a page that did not change, says so and points to the menu.

**The same page** means the same app, address and title. A title may differ only by an edited mark, such as "Diary" and "Diary (Edited)". An address may differ only by a plain `#section`. When a page was saved as new after a break, its text must also pass the rule for copies below.

**Older copies** go only if they are the same page, were saved directly before it, were last on screen at most an hour before the newer version was saved, and practically all of their text is in it:

- At least nine tenths of the lines are there, as often as in the copy. In a copy of fewer than 20 lines, one line may differ.
- A line that differs must appear whole inside a longer line of the open page. For all copies together, one line may instead be a slightly edited version of a line there.
- A copy that is not identical needs at least two words.

Copies are compared with the open page, never with each other, so the comparison cannot drift back through the day.

**A page over 20,000 characters** is saved in parts. The part directly before the open one goes too, but only if this run of Recall made both. We do not guess from sizes and times.

**A very long window** can get a new small part after every quiet minute, so one screen can show many parts. The part directly before the open one goes too, and so does every earlier part that still had at least half of its lines in the window when the open part was saved. As above, only parts from this run of Recall count. Parts that had scrolled away are not part of the open page. Coming back after a pause, or after a window Recall does not record, saves only the new lines as well. The parts before the break then count as seen again, and they follow the same rule.

**Pins** on the removed records go with them.

## Pictures from before the range

Pictures from before the range stay in Timeline, because only the chosen time should disappear from it. Timeline finds pictures through the page's record. So if any are left, the record stays with only the app's name, its bundle ID and the times. The title, address, text, search entries and vectors go. Quick Search does not list it or show its pictures, also not beside speech, and text from a list that was already open can no longer be copied. An opened speech memory can still show them, because it replays the same moment as Timeline. If there are no pictures from then or from the 10 minutes before the page was saved, the record goes completely. Video without a picture list, which stays on this Mac, counts as a picture here.

A page that was saved before the range and changed during it is handled the same way.

These pictures still show the page, and the address that a site rule needs is gone. So **neither the empty record nor its pictures are given to AI apps**, whether or not anything is hidden:

- `RecallDatabase.hiding(_:)` makes the view that every AI-facing part uses. It leaves out empty records.
- `recall feedback` and `recall frame` use it too, because AI apps can run commands.
- The app names Recall remembers between lists are kept apart for this view, and a delete that empties a record drops them.
- It also leaves out a picture when the record at or before its time, or the next one within 10 minutes, is empty. That covers pictures taken just after the switch, before the page was first read, and pictures without a link because the page had not changed for over 10 minutes.

**Recordings of Recall's own windows** are not pages. They are skipped when looking for the open page, its copies and the empty record next to a picture. A delete removes every one made since the oldest text it removes was saved, with its video, because it may show that text. The dialog says so once such a recording has been made. Recall leaves a window out while it shows an empty record or its pictures.

An empty record is recognised by having no title, address or text. Recall never saves such a record otherwise. The text cleanup, also when it works in batches, and the storage limit keep it until no picture is left that depends on it, also pictures without a link. An older version of Recall treats it as a page without text and does not know the rule about AI apps.

## Also good to know

- A record goes whole. Recall can keep several similar screens of one window in one record.
- The last read before the range counts as "in front when it began". Reads are at most 10 seconds apart by default. A gap of more than 30 seconds, or three times `captureIntervalSeconds` if that is longer, counts as no answer.

The database tables, the file formats and `control.json` do not change.

## Where to look

- `Sources/RecallStorage/FrontPages.swift`
- `Sources/RecallStorage/OpenPage.swift`
- `Sources/RecallStorage/RecallDatabase+OpenPage.swift`
- `Sources/RecallStorage/EmptiedPage.swift`
- `Tests/RecallKitTests/DeleteOnlyTheOpenPageTests.swift`
- `Tests/RecallServerTests/EmptiedPageSharingTests.swift`
