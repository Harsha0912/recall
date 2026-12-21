# One image access choice per app, and a generated test card to confirm it

Screen image access was a list of sessions with session codes, launcher names and buttons repeated for each session. People could not tell which app a button applied to, and nothing showed whether an app could actually read an image. Each app now has one row with one current choice, and an app can confirm it can read images without anyone sharing a real screen.

## The row

- Each AI app (Claude Code, T3 Code, Codex) has its own row with a current choice: **Images off**, **Ask before sharing images**, **Share images automatically** or **Can't check**.
- The choice changes only through that row: **Allow Full Access**, **Ask Before Sharing** (keeps the setup) and **Turn Off Images** (removes the setup, so images need a new setup). There is no extra dialog.
- **Allow Full Access** appears once when exactly one signed launcher is connected and eligible. Sessions are grouped only by the exact signed launcher, team and identifier. With more than one eligible launcher, each gets its own button and Recall does not pick one.
- Allow acts only on a session that was shown and is still connected under the same registration. A delayed click from a removed or replaced setup changes nothing, even on the same launcher.
- The disclosure sits next to the decision: images can show passwords and messages, they go to the app and its model provider without asking, and the grant covers every session from that launcher across the projects that use the setup.
- Before and after every change Recall reads the saved setting. A failed read shows **Can't check**, never "Off". Recall refuses that app's images until it can read the setting, and **Turn Off Images** still works without decoding it.
- A message in the row clears when that app's saved setting or connected sessions change.
- "Waiting for your review" appears only for a request that is actually open. The row's status is checked on the Mac and sends no screen image.
- Results are worded for what Recall knows. A sent image is "sent. Recall can't tell whether the app received it." A declined, unprepared or cancelled request names no actor and claims no replacement.
- Session codes, launchers per session, **End Session** and setup text are under **Setup and sessions**.
- The panel refreshes on gate events only while the AI Apps window is open, at most once per batch. There is no repeating timer.
- A review that nobody answers, or an approved image that is never fetched, ends on its own. The gate schedules one wake at the end of each review window and each fetch window, so an open panel stops showing "waiting for your review" without another request. A wake only lets the existing deadlines close what has passed. It never approves, sends or closes a newer request.

## The test card

The visual MCP server, and only that server, lists one more tool, `check_screen_image_access`. Text-only stdio and HTTP servers list neither image tool and refuse both. The text tools are unchanged. With images enabled, the visual catalog is the text catalog followed by `get_screen_image` and `check_screen_image_access`.

- Called with no arguments, it returns a generated PNG with six random digits drawn in it. The digits appear only in the pixels, never in text. The card touches no recording, frame, preview or approval.
- The digits are plain Menlo Bold numerals, a font that ships with macOS in `/System/Library/Fonts/Menlo.ttc`. They replaced seven-segment shapes that text readers misread far more often in a matched comparison. If the system does not return that exact font, no card is sent.
- The app answers by calling the tool again with `answer` set to the digits. Only the same live connection, with the same grant, within 2 minutes, can answer. Each card takes one answer. A new card replaces the old one.
- A card needs full access. In review mode the tool says full access is off and sends no card, so decoding cannot be confirmed before granting.
- Cards share the 6-requests-a-minute limit with image requests, so a looping check can make real requests unavailable for up to a minute.
- A permission change, revoke, disconnect, restart or replacement voids the card and its result, and so does an answer that arrives while the screen is locked. An unanswered card shows as expired in an open window without another call. The gate schedules one wake per issued card.
- The row shows sent, confirmed, not matching or expired. Confirmed means the app read a generated card. It never means a recording exists for a given time, never upgrades the grant and never authorizes real data.

## Where to look

- `Sources/RecallApp/VisualAccessModel.swift` and `VisualAccessView.swift` for the row.
- `Sources/RecallServer/MCP/VisualCheckTool.swift`, `VisualCheckCard.swift` and the card section of `VisualGate.swift`.
- `Tests/RecallAppTests/VisualAccessModelTests.swift`, `Tests/RecallServerTests/MCPVisualCheckTests.swift` and the catalog checks in `MCPVisualTests.swift`.

## Not proven

No real client has run the check. Whether a given app passes tool-result images to its model, and whether that model reads the digits, are unverified.
