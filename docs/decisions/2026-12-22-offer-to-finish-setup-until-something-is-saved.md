# Offer to finish setup until something is saved

Closing the welcome window counts as Skip. On a new Mac that left Recall paused with no end, and the menu said only "Paused".

While Recall is paused with no end and its library has never saved anything, the menu now says that setup isn't finished and offers **Finish Setup…**. Opening Recall again shows the welcome window instead of search, once per launch. After that it opens search as usual, as "Open search in one native panel" (2026-12-12) describes. Recording never starts by itself.

Nothing new is stored. "Never saved anything" means that there are no screen moments, transcripts, sound, video or pins, and that `embedding_queue` has never counted a deleted moment or transcript. So someone who deletes their whole history isn't sent back to setup. A few emptied libraries still count as new: one that only ever held video, pins or sound with no words, and one emptied before layout version 5, which added that count.

Someone who chose **Skip for now** on purpose sees the offer too, until the first thing is saved.
