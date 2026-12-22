# Remember each app's repeated lines between searches

For results found by meaning, search leaves out lines that an app shows on most screens, such as menus, when it picks the preview text. To find those lines it read the last 200 moments of every app in the results, on every search, including each letter typed.

`RepeatedLines` now remembers them for each app. `ServiceSearch` keeps one for as long as it lives, so Quick Search and the local server reuse it.

- **How long:** ten minutes, the same as the indexer, which has always remembered them this way.
- **Deletes:** when indexed text is deleted or replaced, everything remembered is dropped at the next search. It's only ever kept in memory.
- **Hidden apps:** a search with sharing rules uses its own `ServiceSearch`, so it never sees lines remembered without those rules.
- **What can differ:** which moments are found and their order don't depend on this. If an app's menus change within the ten minutes, a preview could include or leave out such a line a little longer than before.
