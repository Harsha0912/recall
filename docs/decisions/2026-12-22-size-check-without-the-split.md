# The storage limit reads the total size only

`RecallDatabase.databaseBytes()` splits the database into text and search vectors by scanning it
with `dbstat`. With a year of generated history (1.5 GB) that scan takes about 0.6 seconds of CPU
and holds the database lock the whole time.

Retention ran it at launch and every six hours: once to compare the total with the limit, once more
after deleting, and once to work out the limit when `storage.budgetGB` is not set. Both only use text and vectors added
together, and that sum is the used page count times the page size, which SQLite already knows.

So retention now asks for the total without the split. `recall status` still shows the split and
still scans. In `BudgetPlan.sizes` and retention's own measurements, `text` holds text and vectors
together and `vectors` is zero.

For a healthy database the total and the deletions are the same as before. One case differs: a
damaged page in the search vectors. The scan read that page, and SQLite then refused further reads
and writes on that connection, so the limit deleted nothing. Now the size check does not touch the
page, so it does not break the connection itself, and the limit can delete old video and audio.
Deleting old text, searching by meaning or updating the search index can still reach the page and
fail in the same way as before. If `storage.deleteOldTextWhenFull` is on and the text step keeps
failing, Recall stays over the limit, so later runs go on removing video and audio older than a day.
