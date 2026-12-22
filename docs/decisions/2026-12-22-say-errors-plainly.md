# Say errors plainly in the icon's tooltip

On a full disk the tooltip said "Recall stopped: SQLite error 13: database or disk is full". Someone new to Recall can't act on that.

- The tooltip now says what happened and what helps, in words the menu and Settings already use. It names Retry only when the menu shows it.
- An error Recall doesn't recognize says "something went wrong" and points to Settings → Status.
- Settings → Status shows the plain words, then the exact error. The log and `recall status` keep the exact error alone.
- Choosing Deny when macOS asks for "Recall database key" has given Keychain error -128. A wrong password may give -25293. Both get the same words: Recall needs its key, nothing was deleted, choose Retry. Retry reads the key again in a way that lets macOS ask.
- The words don't promise that the history is safe. An existing history isn't opened before the key is read, but if `recall.db` is missing, Recall makes an empty file first. So search also says to check the old data folder after moving to a new Mac.
- When an error shows, and what Recall does about it, stays the same.
- The words are chosen from the error's text, because the recording loop hands over text, not the error itself. The tests build that text from the real errors, so a changed description fails a test.
