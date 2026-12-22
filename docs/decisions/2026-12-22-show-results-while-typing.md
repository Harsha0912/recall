# Show results while someone types

Every letter used to hide the list and cancel the search before it. With a few months of history a search takes longer than the gap between letters, so nothing showed until the typing stopped.

- **Early searches.** Once there are three characters, one search at a time may run to its end while typing goes on. The next one takes the newest words. After a pause of 130 ms, a search for older words is stopped and the final one starts. That's the same pause and the same search as before, so the last list is the same.
- **Which list is showing.** A list for earlier words stays up until the next one is ready, and its title names them: “Top matches for “viol””. It's hidden at once when the field is cleared, starts with a different character, or a filter changes. An early search that finds nothing changes nothing.
- **Picking a row.** A row picked with the arrow keys or opened stays picked when the next list has it. If the next list doesn't, nothing is picked and Return does nothing until the next arrow key or letter. Several marked rows are cleared, as a new search always did.
- **Return and clicks** open the row that's on screen. Return used to wait for the newest words. It still does when no list is showing. The list isn't replaced while the pointer is pressed on it or a timeline opened from it is showing.
- **VoiceOver.** Nothing is announced when a list changes.
- **Hidden, excluded and deleted moments.** Early searches go through the same search as the final one.
- **Short words.** One or two characters are only searched after a pause. They match most of history and cost the most.
