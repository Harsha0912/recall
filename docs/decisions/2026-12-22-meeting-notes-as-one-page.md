# Lay out meeting notes as one page

The review window showed a form: labeled boxes, one block of raw quotes and an open transcript. It is now one page with a title, a line of details, headings, lines to type into and checkboxes for to-dos. The transcript is folded at the bottom. Clicking the time beside a quote opens the transcript at that line, and **Back to Note** returns.

Three versions were drawn from the real window with generated data. One kept the transcript in a side panel, which repeated the quotes and took a third of the window. One started empty and asked for a click to add each quote, which brought the form back. A reviewer who had not worked on them chose the page.

The quotes and the rules that pick them are unchanged. They now sit under To-dos, Decisions, Questions or Other quotes, and they are still unverified, so the page says to check them. Every warning about missing sound or people appears in one list under the names. A new warning belongs in `MeetingNotesModel.notices`.

Copy Notes now writes Markdown headings and `- [ ]` checkboxes. Untouched quotes keep their quotation marks, exact UTC time and source. An edited quote is marked as edited. The page shows local times.

Moving to a line puts the cursor at its end. macOS normally selects the whole line, so the next key would replace a quote after a blank line is deleted. The app has no Edit menu, so the window handles Command-A, C, X, V, Z and Shift-Command-Z itself, as the search window does.

This replaces two details in earlier notes. In [`2026-12-19-meeting-notes-review.md`](2026-12-19-meeting-notes-review.md), a refresh cleared the old draft at once. Untouched quotes now stay in place until the new transcript is read, so the cursor keeps its line, and an untouched draft cannot be copied until then. In [`2026-12-19-meeting-invite-suggestions.md`](2026-12-19-meeting-invite-suggestions.md), Use Calendar Suggestions is now **Fill From Calendar…** in the **…** menu.

Any edit, including a ticked box or an added line, stops a refresh from replacing the draft and makes closing ask first. Nothing is saved to disk, and no table or stored format changed. Reverting this one commit restores the old window and keeps the question before closing.

The tests written for this window run only in a virtual Mac, so they never put windows on someone's screen. The line about withheld and late speech stays visible while the transcript is folded.

See `Sources/RecallApp/MeetingNotesPage.swift` and `Tests/RecallAppTests/MeetingNotesPageTests.swift`.
