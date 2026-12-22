# The storage limit reads the total size only

`RecallDatabase.databaseBytes()` splits the database into text and search vectors by scanning it
with `dbstat`. With a year of generated history (1.5 GB) that scan takes about 0.6 seconds of CPU
and holds the database lock the whole time.

Retention ran it at least twice at launch and every six hours: once to work out the limit and once
to compare the total with it. Both only use text and vectors added together, and that sum is the
used page count times the page size, which SQLite already knows.

So retention now asks for the total without the split. `recall status` still shows the split and
still scans. In `BudgetPlan.sizes` and retention's own measurements, `text` holds text and vectors
together and `vectors` is zero.
