# Accessibility actions follow the moment, not the row number

VoiceOver reads a search result first and acts on it later. In between, the list can change, because new moments arrive or a new search lands. Each row's accessibility element only knew its row number. So Open, Copy text, Show in Timeline or Add to selection could reach another moment than the one that was read.

Now an element belongs to one moment and moves with it when the list changes. If the moment leaves the list, its element does nothing and has no text. A result that isn't saved yet has no ID, so its element lasts until the list changes.

A moment is matched by its ID and its start time. The number of a deleted speech line can be used again for new speech, so the ID alone isn't enough.

"Remove from selection" only removes, and "Add to selection" only adds, also when the selection changed after the name was read.

**Not solved:** "Select through here" ends at the row that was read, but without a selection it starts at the keyboard's row. If new moments push that row out of the list, the keyboard is on the newest row, and the range starts there.

Nothing is announced when the list changes, as before.
