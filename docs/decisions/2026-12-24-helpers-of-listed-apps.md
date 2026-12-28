# Which programs count as an app on Recall's own list

Recall's own list holds password apps and the macOS password prompt. For text and video, a program belongs to a listed app when its bundle ID is the listed one, or starts with it and a dot.

- An app a person adds counts by its exact ID in text, together with its web apps. Someone who leaves out Chrome keeps the text of Chrome Canary.
- Sound has its own rules. The check for a listed app without a window needs the exact ID: a helper in the menu bar may run without one all day, and must not silence every other app.
- So a helper can be added in **Settings > Never Recorded**, where its exact ID counts for that check too. Removing it says that its text and video stay left out.
- "Hidden from AI" has its own rule, by the exact ID and its web apps.

See `ExclusionList.swift`, ListedAppHelpersTests, ExclusionListTests, ExclusionEntryTests and `aHelperOfAListedAppWithNoWindowDoesNotSilenceOtherApps`.
