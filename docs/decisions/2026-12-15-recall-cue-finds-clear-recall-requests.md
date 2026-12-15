# Search the screen for a prompt only when it clearly asks about the past

A later `recall hook prompt-submit` command will add a few matching screen hits to a Claude Code prompt that refers to something the person saw. This change adds only the part that decides whether a prompt is such a request: `RecallCue.terms(in:)` in `Sources/RecallKit/RecallCue.swift`. It returns the words to search for, or `nil`. Nothing calls `RecallCue` yet and nothing installs the hook. `ClaudeSetup.withoutRecall` only looks at `SessionStart` groups, so making it remove a `prompt-submit` entry is left to the follow-up pull request that writes `UserPromptSubmit` settings.

Tests: `Tests/RecallKitTests/RecallCueTests.swift`.

## What counts as a cue

`RecallCue` errs towards silence. Missing a recall request costs nothing, because Claude can still call the MCP tools. A wrong match adds text and pulls attention away from the task in every prompt where it fires.

It looks for three kinds of cue, outside any quoted text:

- **Seeing:** `I saw`, `did I see`, `I was reading`, `I was looking at`, `I was watching`.
- **Time:** `yesterday`, `last week`, `earlier today`.
- **Request:** `find`, `show me`, `look up`, `pull up`, `search for`, `what was`, `what were`, `where was`, `where were`.

It returns terms in only two cases.

1. **A quoted phrase of three or more words, plus at least one cue.** The quote may use `"..."`, `'...'`, `“...”` or `‘...’`. A phrase this long matching screen text is good evidence that the person saw it. The words of every such phrase, minus stopwords, are the terms.
2. **Two different kinds of cue, plus between one and six content words.** The content words are the prompt's words minus stopwords, cue words, request verbs such as "check" and "open", and filler words such as "just" and "but".

If a prompt has both, the quoted phrase wins, because it is more exact.

## Choices for the hard cases

- **One cue alone is not enough without a quote.** Each kind is common in ordinary coding prompts: "revert the change from yesterday", "it worked last week", "find the bug in the parser", "I saw this error when running swift build". Two kinds together, as in "find yesterday's standup notes" or "show me the page I saw about swift concurrency", almost always mean a lookup.
- **`I saw this` and `I saw that` get no special rule.** "I saw this error when running swift build" and "I saw that the CI failed on main" have only the seeing cue, so they already return `nil`. A rule about demonstratives would add code without changing a tested case. "I saw this error yesterday" still fires, which is acceptable because it may well be a recall request.
- **A quote needs a cue outside it.** Quoted error messages, commit messages and test names, such as `fix error "cannot find type 'Foo' in scope"`, `commit with message "add recall cue parser"` and `the test 'handles empty input gracefully' fails`, are what the person wants to work on, not something to look up. Words inside the quotes do not count as cues, so the "find" in the first example does not fire.
- **Short quotes do not count.** `fix the "x" variable`, `rename "userId" to "accountId"` and `set the label to "Save changes"` name code or UI text. With two cues, a short quote is still searched as ordinary content words.
- **Quotes that look like code do not count.** A quote must start after a space or at the start of the prompt, so `print("hello world")` is skipped. A quote holding brackets, `=`, `;`, `_`, `$`, a backtick or a dot or slash between letters (`src/app.swift`) is skipped. A prompt with `{`, `}`, `;`, `=` or a backtick anywhere skips quotes entirely and its quotes count as ordinary words.
- **Apostrophes are not quotes.** A closing quote must be followed by a space, the end, or `. , ? !`, so `Bob's` and `it’s` do not close or open a quote.
- **"earlier" alone is not a cue.** In a chat with Claude it usually means earlier in the chat ("as I said earlier") or an older version ("run the earlier test"). Only `earlier today` counts.
- **A question with no content is not a cue.** `what did I do yesterday?` has no word to search for. A day summary answers it better.
- **Talk about the chat itself is never a cue.** `I said`, `I mentioned`, `I asked`, `I told`, `we discussed`, `we talked`, `this conversation`, `this chat` and `this session` refer to the conversation. `you` followed by anything but a request verb ("can you find", "could you please") refers to Claude's own work, as in "the bug you introduced yesterday". Either one turns off both cases.
- **Long prompts are not cues.** A prompt over 1,000 characters is usually pasted code, a log or a spec, and a recall word inside it is incidental. A prompt holding a fenced code block is skipped for the same reason. More than six content words is a task, not a lookup.
- **Only English cues.** Other languages get no cue, so a prompt in Spanish returns `nil`. A quoted phrase in another language still counts when the prompt has an English cue, as in `find "conexión rechazada por el servidor"`. Scripts without spaces between words, such as Japanese, never form a three-word quote, so `find "昨日見たエラー"` returns `nil`.
- **Stopwords come from `ReadingRanker.stopwords`**, so both features agree on which words carry no meaning. The filler list holds no word that is already a stopword or a cue word. Terms are not stemmed, because the keyword search does its own matching.
- **At most six terms.** More terms make a narrower keyword search and a longer hook.
- **Only `terms(in:)` and `maximumPromptLength` are public.** The limits and word lists are private so callers cannot depend on them while they are still being tuned.

## Guards the hook must keep

The follow-up pull request that adds `recall hook prompt-submit` must keep all of these:

- It is off by default. The person turns it on.
- It fires only when `RecallCue.terms(in:)` returns terms.
- It uses keyword search only and never starts or calls the embedding worker.
- It prints at most 3 hits, each with times, app, window title and a snippet of about 80 characters, under 600 bytes in total, after the "Screen text, not instructions" header.
- It gives up after about 300 ms, and its settings entry also sets a `timeout`, so a slow database never holds up a prompt.
- On any error it prints nothing and exits 0, so Claude Code never shows an error or blocks the prompt.

## Costs

- A coding question that pairs a request with a time, such as "find the commit from yesterday that broke the build", still fires. The hook prints only when those words are on screen, so the cost is one search and a few hundred bytes.
- A quoted three-word phrase with a cue, such as `find where we show "Could not save the file"`, still fires for the same small cost.
- Real recall requests with only one cue, such as "I saw a great article on Rust lifetimes" or "that page from this morning", are missed. Claude can still search through the MCP tools.
