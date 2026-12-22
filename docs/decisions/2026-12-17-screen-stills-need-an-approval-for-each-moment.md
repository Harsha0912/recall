# Share a screen still over MCP only after an approval for that exact image

Text tools can tell an AI app what was on screen. They cannot show it. This adds the code that can return a recorded frame as an MCP image block, and keeps it switched off: nothing in the app, the CLI or the local server turns it on.

## What you get today

Nothing changes. Over stdio and HTTP, `tools/list` still returns nine tools, and a call to `get_screen_image` gets the same "Unknown tool" error as any other unknown name. The tenth tool exists only on an `MCPServer` built with a `VisualChannel`: a `VisualGate` and a connection that gate attested. Nothing outside tests builds one. No setting, environment variable or tool argument can turn it on.

## The rule

Access to screen text is not access to pixels. A still is shared only when the person approved that exact image for that exact connection.

- A connection is attested once, from evidence a signed Recall relay supplies: a one-time 32-byte nonce no older than 10 seconds, the same user, a specific signed relay and a specific signed launcher in another process, and a registration with an owner. Shells, interpreters and other generic runtimes are refused as launchers. The client name a caller sends is never used.
- Before any request, the connection must be paired: the person matches a short code shown for that connection. Pairing ends when the connection closes, when the person revokes that session, or when the app revokes everything at once, for example on screen lock or sleep. A session the person revoked is closed and cannot ask for a new code. After everything is revoked, each open connection has to pair again with a new code.
- Each request opens one attempt bound to its connection. A newer request on the same connection ends the older one, even while it is being decoded. A connection can make at most 6 requests a minute.
- The person previews the candidate stills and approves once. The approval names each still's frame, which must be one of the candidates offered, its display, capture time and the SHA-256 of its image bytes. Only the connection that asked can fetch it, once, within 60 seconds. A review expires after 2 minutes.
- An approval holds no pixels. The server decodes the frame again, encodes it the same way and shares it only when every digest matches. So the bytes sent are the bytes that were approved.
- The fetch spends the approval the moment the reply is handed to the connection, before any byte is returned, and nothing can undo or repeat it after that. The transport then reports once whether all, part or none of the reply was written: only a whole write is recorded as delivered, a part as interrupted, none as failed, and no report within 30 seconds as unconfirmed, raised on its own at that deadline. Delivered means released to the paired session, not received by it.
- Declining, revoking, disconnecting or a newer request ends an open attempt at once, including one being decoded. While the screen is locked, or the pairing or registration is gone, nothing can be approved, fetched or delivered, and an approved attempt that is fetched then is ended. A fetch the client cancels before anything is sent keeps the approval for the same connection.
- A request is `at`, one exact UTC time, or `since` and `until`, an exact interval of at most 60 seconds. Relative times such as `2h` and times with another offset are refused. A reply carries at most 3 stills. An interval is all or nothing: if any approved still fails a check, nothing is shared.
- Candidates come only from frames that pass every check below at request time, read under one copy of the settings. An interval samples up to 3 of them, first, middle and last, so a frame hidden by any rule never takes a place or shifts the others. For `at`, the newest frame at or before that time is the only candidate, and only if it passes; an older frame is never offered instead.
- A reply carries only what the person saw: each still's bytes, capture time, its offset from the requested time and its display. It carries no app name, speaker, speech, transcript time or count of other frames. Spoken and written text stays behind the text tools and their own rules.
- For `at`, the still is the newest frame on its display at or before that time, at most 5 seconds old, with the same app still seen at that time and the same video file still recording. A later frame is never used. Times are compared to the millisecond.
- Every refusal of a well-formed request that was looked up gives the same reply, "unavailable" with no pixels. Since December 22, 2026 a refusal decided before the lookup, a finished request and a choice between displays have their own replies, see `2026-12-22-match-a-remark-to-its-own-screen.md`. So a refusal does not reveal whether a hidden app or a deleted frame was there. The one exception is older than this change: when the settings file cannot be read, every tool call gets a JSON-RPC error before the tool runs.
- The tool says it is not read-only, because a fetch spends an approval.

## What is checked

`VisualEvidence.source` in `Sources/RecallServer/RecallQueries+Visual.swift` runs for the preview, and for a fetch both before decoding and after it, each time with freshly read settings:

- A witness of the apps visible in that frame, from the capture record through a `VisualOrigin`. A frame with no witness, an empty list or a blank app is refused. Every witnessed app is checked against excluded apps and hide-from-AI rules. Any browser window, or any browser app in the list, is refused while hidden sites exist. The only origin in this change proves nothing, so every frame is refused until a capture record backs it.
- The frame row, its video file row and that no other frame shares its instant.
- One display per request. Until December 22, 2026 a second display recorded within an hour refused every picture. See `2026-12-22-match-a-remark-to-its-own-screen.md`.
- No away stretch within 2 seconds.
- A linked moment, and a known app in front that was seen both at or before the frame and at or after it, with the same app in every moment within 2 seconds.
- Excluded apps, blocked sites, private-window titles and hide-from-AI rules, against every one of those moments across its whole seen span. A browser in front with no known address is refused.
- The visual record is not turned off.

Decoding reads the encrypted file into memory (`VisualMovie`), so no plain copy of the video is written.

## What it costs

- A still is a JPEG with a longest edge of 768 pixels and at most 196,608 bytes, so three fit in one reply under 1 MiB. It carries no Exif or other metadata. Small text on a large screen may not be readable.
- Pixels are not masked. The preview before approval is the only protection for a secret that is visible in the image.
- The witness lists apps, not sites or private windows. A site blocked after capture, or a private browser window, behind the front app is caught only when hidden sites exist, or by the person in the preview.
- A moment's span is read as one unbroken sighting. A hidden app with no title and no text that was in front for a moment between two sightings of the same app leaves no trace in the moments.
- Anything unclear is refused: an app change within 2 seconds, a frame with no linked moment, a frame whose pixels changed while the text did not.
- Sharing depends on the decode and the JPEG encoder giving the same bytes twice. If they ever differ, the reply is "unavailable".
- One encrypted video file at a time is read into memory to decode a frame, up to 256 MB.
- An expired review or fetch window is noticed on the next call to the gate, so the approval window should count down from the deadline it was given.
- The screen lock, pairing and registration are read again just before the final commit. The app must also tell the gate when they change, so open attempts end at once.
- The relay, the pairing screen, the approval window and the capture witness are not part of this change.

Tests: `Tests/RecallServerTests/MCPVisualGateTests.swift`, `MCPVisualTests.swift` and `MCPVisualEvidenceTests.swift`, on synthetic recordings and injected relay evidence. The protocol tests go through `MCPServer.handle`.
