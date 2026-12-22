# Search reads on its own connections

Recall used one database connection for everything, behind one lock. A search made the next save wait, a save or cleanup made search wait, and a meaning search read every stored vector one page at a time.

## Decision

- `Database.reading` runs a read on one of up to four extra connections. They open when first needed, can't write (`query_only`) and never create a file. SQLite's WAL mode lets them read while a save is in progress.
- A read inside a write transaction stays on the writing connection, so it sees its own changes.
- Meaning search reads the vectors in three parts at once, and word search runs beside it. The parts are merged in stored order, so ties and results are the same as before.

## Limits

- Each extra connection uses its own page cache of about 2 MB.
- The key stays in memory for as long as the database is open, so a later connection can be opened. SQLCipher already keeps it in memory for the open connection.
