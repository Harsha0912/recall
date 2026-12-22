# Accessibility actions follow the moment, not the row number

VoiceOver reads a search result first and acts on it later. In between, the list can change, because new moments arrive or a new search lands. Each row's accessibility element only knew its row number. So Open, Copy text, Show in Timeline or Add to selection could reach another moment than the one that was read. A selection can be handed to an AI app, so that one matters most.

Now an element belongs to one moment and moves with it when the list changes. If the moment leaves the list, its element does nothing and has no text. A result that isn't saved yet has no ID, so its element lasts until the list changes.

"Add to selection" and "Remove from selection" still switch the mark. If the mark changed after VoiceOver read the action's name, it does the opposite of the name.

Nothing is announced when the list changes, as before.
