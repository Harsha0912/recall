# Keep a Claude Code entry until its owner chooses to replace it

`recall connect` and the welcome window removed the user-level `recall` entry, then added a new one. A custom entry disappeared without a word. If adding failed, nothing was left. The `recall-visual` setup did the same.

## Decision

Recall reads the user-level entry from Claude Code's own settings file before it changes anything. That is `.claude.json` in the home folder, or in `CLAUDE_CONFIG_DIR` when that is set. An older, non-empty `.config.json` in the configuration folder comes first, as it does in Claude Code.

- No entry: add it, with no extra step.
- The same command, arguments and data folder: leave it alone and carry on.
- Anything else: say what it runs and change nothing. `--replace` or **Replace Entry** replaces it. The app replaces only the entry it showed.
- Unreadable settings: leave the entry alone.

Running `recall connect` without `--prompt-hook` still turns the prompt hook off when it leaves an entry alone. No other hook changes then.

## Recall's own image entry

A `recall-visual` entry is Recall's own when it has this Recall's path, `mcp-visual`, this data folder and a registration ID, with no variables or other settings. The ID may be out of date, because **Turn Off Images** ends the registration but leaves the entry.

- `recall connect --visual` updates its own entry without asking, with the same copy and restore as any replacement.
- `recall connect --visual --revoke` always ends the registration first. It then removes its own entry, old ID or not. Any other entry stays, and so does everything when the settings can't be read. Recall says which it was.
- The command copied from the app still only adds. Its text explains what to do about an out-of-date ID.

## Replacing safely

Before replacing, Recall saves the old entry in a file only the user can read, next to the settings. If the new entry isn't there afterwards, it puts the old one back with `claude mcp add-json` and checks. The copy is deleted once the entry is confirmed. Otherwise Recall says where it is.

The commands people copy only add. Claude Code refuses to add a name that already exists.

## Tradeoffs

- `claude mcp get` and `claude mcp list` start servers to check their health and print text meant for people. Reading the file avoids both, but depends on where Claude Code keeps it. If that moves, Recall sees no entry and tries to add one, which Claude Code refuses when the name is taken.
- The summary leaves out argument values, web addresses beyond the host, and variable values other than the data folder, because they can hold secrets.
- Putting an entry back passes it on the command line for a moment, as `claude mcp add` already does.
- Quitting Recall between the remove and the add can still leave no entry. The saved copy remains, and `--replace` says beforehand where to look.
- Whether Claude Code forgets a web server's sign-in when its entry is removed is unknown. An entry put back may need signing in again.
- An entry for a Recall in another place counts as different, so moving the app needs one confirmation.
