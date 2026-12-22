# Stop a search as soon as it's typed past

Each letter typed in Search cancels the search before it. The cancelled search still finished its current database query, and the new one waited for it. After a short word that wait could be longer than the search itself.

SQLite now asks every 1,000 steps whether the search is still wanted, and stops if it isn't. The task then ends with the usual cancellation, so nothing half-finished is shown.

- **Only searches.** The check is on while a keyword query or a page of vectors is read, and is removed before the database is let go. Saves, deletes and cleanup never run with it, even in a cancelled task.
- **A search cancelled before its turn** no longer starts its query.
- **Same results** for every search that finishes.
