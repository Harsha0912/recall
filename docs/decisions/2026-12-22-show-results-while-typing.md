# Show results while someone types

Every letter used to hide the list and cancel the search before it. With a few months of history a search takes longer than the gap between letters, so nothing showed until the typing stopped.

- **Early lists use the words only.** From four characters on, each letter starts a search for the exact words, without matching by meaning. That's short enough to finish between letters for most words. Only one runs at a time, and the next takes the newest words.
- **The full search** starts after the same 130 ms pause as before and is the same search, so the last list is the same. It waits for an early search that's still running, for at most a quarter of a second after that one began. A new letter stops a full search that matches by meaning at once.
- **What we tried first:** letting full searches run while typing. People leave about 150 ms between letters, longer than the pause, so each one was stopped before it finished. No list ever showed, and it used a third more processor time.
- **Which list is showing.** A list for earlier words stays up until the next one is ready, and its title names them: Word matches for “viol”. It's hidden at once when the field is cleared, starts with a different character, or a filter changes. Once hidden, it only comes back if the very same search is typed again. An early search that finds nothing changes nothing. When only words or a phrase count, it's also the full search, so No matches waits for the pause.
- **Picking a row.** A row picked with the arrow keys or opened stays picked when the next list has it. If the next list doesn't, nothing is picked and Return does nothing until the next arrow key or letter. Typing clears marked rows, as a new search always did.
- **The list waits for the person.** If they scroll down or mark rows after the last letter, the next list stays back until they scroll up and clear the marks, or type on. The title then says Scroll up for all matches, or Clear the selection for all matches. We first carried marks and the scroll place over to the full list. But that list has other rows, so marks went missing and rows moved under the pointer.
- **Return and clicks** open the row that's on screen. Return used to wait for the newest words. It still does when no list is showing, and no early list shows until then. The list isn't replaced while the pointer is pressed on it or a timeline opened from it is showing.
- **VoiceOver.** Nothing is announced when a list changes.
- **Hidden, excluded and deleted moments.** Early lists come from the same search code as the final one, with the same filters.
- **Short words.** Up to three characters are only searched after a pause. They match most of history and cost the most.
- **Typos and other wording** only show up in the full list, because early lists don't match by meaning.
- **Recording Recall's own windows.** That check reads the saved moments behind whatever is on screen before keeping a picture. It used to treat the list as empty while a search was running. Now it checks a list for earlier words as well, for as long as it shows.
- **Very long histories.** An early search that takes more than about a quarter of a second is stopped by the full one. With a year of history, common words may take longer than that, so steady typing can still show nothing. That hasn't been measured.
