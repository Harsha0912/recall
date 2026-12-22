# Open results and lists without reading all of history

Opening a result asks for the moments around it. A moment can last a while, so the query couldn't use the time index to skip earlier ones: any old moment might still have been going. It read every moment. The app and speaker lists beside Search read every row as well, before the first results could show.

- **Moments around a result.** Recall now remembers how long the longest moment lasted, and starts reading that far before the time it wants. It learns this while it reads the app list, and every save in the app raises it. If another process has written to the database, or the list hasn't been read yet, it reads everything as before.
- **App and speaker lists.** They're read in pages, with a short pause between them so saves and searches get their turn. They load after the first results are on screen. The first load takes longer than before because of the pauses.
- **The app list is remembered** between openings, and only new rows are read after that. It's dropped when anything is deleted or another process writes. A list with hidden apps or sites is always read fresh and never remembered.
- **Same results.** Rows and order don't change. Names used at exactly the same moment are now always in the same order.
- **What stays in memory.** App names and the length of the longest moment, until Recall quits. No text, titles or addresses.
