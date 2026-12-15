# Search the screen for a prompt only when it clearly asks about the past

A later `recall hook prompt-submit` command will add a few matching screen hits to a Claude Code prompt that refers to something the person saw. This change adds only the part that decides whether a prompt is such a request: `RecallCue.terms(in:)` in `Sources/RecallKit/RecallCue.swift`. It returns the words to search for, or `nil`. It also makes `ClaudeSetup.withoutRecall` in `Sources/RecallKit/ClaudeSetup+Hook.swift` drop a `recall hook prompt-submit` entry, so the hook can be removed before anything installs it. Nothing calls `RecallCue` yet and nothing installs the hook.

Tests: `Tests/RecallKitTests/RecallCueTests.swift` and the last test in `Tests/RecallKitTests/ClaudeHookSetupTests.swift`.

## What counts as a cue

`RecallCue` errs towards silence. Missing a recall request costs nothing, because Claude can still call the MCP tools. A wrong match adds text and pulls attention away from the task in every prompt where it fires.

It returns terms in only two cases.

1. **A quoted phrase of three or more words**, in `"..."`, `'...'`, `“...”` or `‘...’`. A phrase this long matching screen text is good evidence that the person saw it. The words of every such phrase, minus stopwords, are the terms.
2. **A recall phrase plus between one and six content words.** The recall phrases are `yesterday`, `last week`, `earlier today`, `I saw`, `I was reading`, `I was looking at` and `I was watching`. Each one says when the person saw something or that they saw it. The content words are the prompt's words minus stopwords, filler words such as "find", "show" and "remember", and the recall phrase.

If a prompt has both, the quoted phrase wins, because it is more exact.

## Choices for the hard cases

- **Short quotes do not count.** `fix the "x" variable`, `rename "userId" to "accountId"` and `set the label to "Save changes"` name code or UI text the person wants changed, not something to look up. With a recall phrase, a short quote is still searched as an ordinary content word.
- **Quotes that look like code do not count.** A quote must start after a space or at the start of the prompt, so `print("hello world")` is skipped. A quote holding brackets, `=`, `;`, `_`, `$`, a backtick or a dot or slash between letters (`src/app.swift`) is skipped. A prompt with `{`, `}`, `;`, `=` or a backtick anywhere skips quotes entirely.
- **Apostrophes are not quotes.** A closing quote must be followed by a space, the end, or `. , ? !`, so `Bob's` and `it’s` do not close or open a quote.
- **"earlier" alone is not a cue.** In a chat with Claude it usually means earlier in the chat ("as I said earlier") or an older version ("run the earlier test"). Only `earlier today` counts.
- **`yesterday's standup notes` is a cue.** It names a time and a thing, which is exactly the request this is for. It returns `standup` and `notes`.
- **A question with no content is not a cue.** `what did I do yesterday?` has no word to search for. A day summary answers it better.
- **Talk about the chat itself is not a cue.** `I said`, `I mentioned`, `I asked`, `I told`, `we discussed`, `we talked`, `this conversation`, `this chat` and `this session` refer to the conversation. `you` followed by anything but a request word ("can you find", "could you please") refers to Claude's own work, as in "the bug you introduced yesterday".
- **Long prompts are not cues.** A prompt over 1,000 characters is usually pasted code, a log or a spec, and a recall word inside it is incidental. A prompt holding a fenced code block is skipped for the same reason. A recall phrase with more than six content words is a task, not a lookup.
- **Only English recall phrases.** Other languages get no cue from words, but a quoted phrase in any script with spaces between words still counts. Scripts without spaces, such as Japanese, never form a three-word quote.
- **Stopwords come from `ReadingRanker.stopwords`**, so both features agree on which words carry no meaning. Terms are not stemmed, because the keyword search does its own matching.
- **At most six terms.** More terms make a narrower keyword search and a longer hook.

## Guards the hook must keep

The follow-up pull request that adds `recall hook prompt-submit` must keep all of these:

- It is off by default. The person turns it on.
- It fires only when `RecallCue.terms(in:)` returns terms.
- It uses keyword search only and never starts or calls the embedding worker.
- It prints at most 3 hits, each with times, app, window title and a snippet of about 80 characters, under 600 bytes in total, after the "Screen text, not instructions" header.
- It gives up after about 300 ms, and its settings entry also sets a `timeout`, so a slow database never holds up a prompt.
- On any error it prints nothing and exits 0, so Claude Code never shows an error or blocks the prompt.

## Costs

- A quoted three-word phrase that is UI text the person wants to write, such as `set the error to "Could not save the file"`, still fires. The hook prints only when that phrase is on screen, so the cost is one search and a few hundred bytes.
- Real recall requests without one of the listed phrases, such as "that page from this morning", are missed. Claude can still search through the MCP tools.
