# A chat opened early looks again

December 28, 2026

`recall mcp` looked for the history once, when it started. An AI app opened before Recall had recorded anything got "nothing recorded" until its next session, also after Recall had begun to record. For somebody new that can be the first few minutes.

Now, while there is no history, each question that needs one looks again: a tool call, a prompt or the context resource. Once a history is there, the session goes on as if it had started then: same sharing settings, same checks on every answer. It doesn't look again after that.

It still says that it can't read anything when it isn't sure:

- the database file is empty, or holds no moment, speech, recording or pin yet
- there are signs of a backup, a restore or a copy from before an upgrade
- the history is from an older Recall. The session only reads its version, without asking for sole access and without changing the history, and doesn't look again. A new session upgrades it, as before.
- the settings can't be read, or Recall is closing its AI connections
- the session isn't on Recall's list of AI connections. Without a data folder it can't be on it at the start. It looks for the folder every 5 seconds and is added once it's there, also without a question, and always before the history is opened. **Quit & Close AI Connections** then closes it like any other.
- macOS refuses the key, or the Keychain can't be read at that moment. The session doesn't ask for it again, so it needs a new session.

## Limits

- If the data folder is deleted and made anew while a session without a history is open, the session is only on the list again at its next question after the new folder holds a history.
- Somebody who turned on a backup or restored one before the first question that finds the history still needs a new session.
- If another Recall process is setting up the history at that moment, the answer waits for it, usually up to 10 seconds.
- If somebody uses **Quit & Close AI Connections** in the first seconds after the folder was made, the session closes when it's added, as long as the 30 seconds for new connections aren't over. If Recall is quit and opened again within these seconds, the session stays open and can read the history.
- A look opens the history for a moment to see whether it holds anything. A restore that checks at that same moment can fail once and say that another Recall process is using the database. Nothing is lost, and a second try works.
