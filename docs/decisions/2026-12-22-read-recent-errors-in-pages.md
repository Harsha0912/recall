# Read recent errors in pages

`get_recent_errors` has no limit on its range. It used to read every screen in the range with its full text in one database read. The app's local server shares its database connection with recording, so a save had to wait for that whole read.

- Screens are now read 200 at a time, and a save can go ahead between pages.
- Only the times, apps, titles and addresses are kept after a screen is checked, not its text. A fingerprint of each window's latest text avoids checking the same text again.
- Screens without the bytes of any error marker are skipped before the slower text search. The markers are plain ASCII, so a match always contains those bytes.
- Searches and reading times are only worked out when there is an error to show.

For the same saved screens the answer is the same, except for recordings of Recall's own windows. The pages leave those out, as search and latest results do unless Recall is chosen, and so does the last read. An old error shown again in a Recall window would otherwise look new. Screens can change while the pages are read. One deleted before its page is read is left out; one deleted after that can still be in that answer.

The last read finds screens that began before the range and were still open in it. It has no pages: it returns few screens, but it checks every older one in one read, as before.
