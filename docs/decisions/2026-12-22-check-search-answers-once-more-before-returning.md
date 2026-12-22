# Check search answers once more before returning them

A search by meaning waits for the model to read the question, sometimes for seconds when the model is starting. Recall used to read keyword matches before that wait and return them after it. Text deleted during the wait was still in that one answer.

## Decision

`SearchService` asks the model first and reads the history after it. Right before it returns, it looks up every row it used in one database read. If any row is gone, hidden by the sharing rules, or replaced by different speech with the same ID, it reads the history again without asking the model again. After three reads it leaves out the missing rows and returns the rest. If the check itself fails, the search fails.

`PanelSearch` can ask the model more than once for one page, so it checks each finished page the same way and reads the page again if a row is gone.

The app, `recall search`, Local Server and MCP all use this path. `ask` already checked its evidence again at the end, one row at a time. It now finishes with the same single read.

MCP, authorized Local Server requests and `recall search` also read the sharing rules again after the search. If a rule changed during the wait, they search again under the new rules. `recall search` takes new rules only while the data folder still holds the history it opened. A replaced folder has its own rules, and those must not apply to the old history.

## Consequences

- One more read by ID for each search. It compares speech text but does not read screen text.
- A row whose window title or text changed during the search is still returned as it was read. A changed page is not a deleted one.
- A rule change during a request makes that request ask the model again. A newly saved copy of a Recall window counts as a change too. After three searches the request fails and says to try again.
- If rows keep disappearing during three reads in a row, the answer can be shorter than usual, and a remaining copy of a deleted page can be missing from it. The next search finds it.

Tests: `SearchServiceTests.swift`, `PresentRowsTests.swift`, `SearchWaitTests.swift`, `SearchRuleChangeTests.swift` and `PanelWaitTests.swift`.
