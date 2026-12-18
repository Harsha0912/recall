# Share a screen still over MCP only after an approval for that exact image

Text tools can tell an AI app what was on screen. They cannot show it. This adds the code that can return a recorded frame as an MCP image block, and keeps it switched off: nothing in the app, the CLI or the local server turns it on.

## What you get today

Nothing changes. `tools/list` still returns nine tools, and a call to `get_screen_image` gets the same "Unknown tool" error as any other unknown name. The tenth tool exists only on an `MCPServer` built with a `VisualSharing` value, through an initializer that is internal to `RecallServer`. Only tests use it. No setting, environment variable or tool argument can turn it on, and passing `approved` or `registration` as an argument is refused as an unknown parameter.

## The rule

Access to screen text is not access to pixels. A still is shared only when an approval names that exact image for that exact recipient.

- The approval names the frame row, its capture time, its display, the SHA-256 of the image bytes, the data folder, the user and the recipient. It lasts at most 10 minutes.
- One request uses up every approval it picks, whether or not the still is then shared. A second request cannot probe the same approval at another time to learn when the screen changed.
- The recipient is an AI app registration: the app and the registration ID in its `mcp-<app>.json` owner file. The server reads that file on every call and again after decoding. A disconnect, or the same ID under two apps, suspends every approval for it, and a new registration always gets a new ID, so old approvals never match it. The client name a caller sends is never used.
- An approval holds no pixels. The server decodes the frame again, encodes it the same way and shares it only when the digest matches. So the bytes sent are the bytes that were approved, and deleting a recording ends its approvals with no extra work.
- A request is `at`, one exact UTC time, or `since` and `until`, an exact interval of at most 60 seconds. Relative times such as `2h` and times with another offset are refused. A reply carries at most 3 stills. In an interval, a still that fails a check is left out and the others are still shared.
- For `at`, the still is the newest frame on its display at or before that time, at most 5 seconds old, with the same app still seen at that time and the same video file still recording. A later frame is never used, and neither is the nearest frame within 10 minutes that `/v1/frame` accepts. Times are compared to the millisecond, so asking for a still at the time its reply reported finds it.
- Every refusal of a well-formed request gives the same reply, "Unavailable" with no pixels, so a refusal does not reveal whether a hidden app or a deleted frame was there. The one exception is older than this change: when the settings file cannot be read, every tool call gets a JSON-RPC error before the tool runs.
- The tool says it is not read-only, because a call spends approvals.

## What is checked

`VisualEvidence.source` in `Sources/RecallServer/RecallQueries+Visual.swift` runs before decoding and again after it, each time with freshly read settings:

- The frame row, its video file row and that no other frame shares its instant.
- No other display recorded anything within an hour before or after, and no frame from another display within 2 seconds.
- No away stretch within 2 seconds.
- A linked moment, and a known app in front that was seen both at or before the frame and at or after it, with the same app in every moment within 2 seconds.
- Excluded apps, blocked sites, private-window titles and hide-from-AI rules, against every one of those moments across its whole seen span. A private-window title is refused even when private windows are recorded.
- The visual record is not turned off.

Decoding reads the encrypted file into memory (`VisualMovie`), so no plain copy of the video is written.

## What it costs

- A still is a JPEG with a longest edge of 768 pixels and at most 196,608 bytes, so three fit in one reply under 1 MiB. It carries no Exif or other metadata: the encoder keeps only the JFIF header, the tables, one frame header and the scans, and those are the bytes that are previewed, hashed and sent. Small text on a large screen may not be readable.
- Pixels are not masked. The redaction rules cover text only, so the preview before approval is the only protection for a secret that is visible in the image.
- A frame is judged by the app in front. A hidden app in a window behind it, or beside it in split view, can still appear. So can a hidden app on a second display that recorded nothing within the hour, or whose video file was still open. The preview has to carry that weight until frames record which windows were on screen.
- A moment's span is read as one unbroken sighting. A hidden app with no title and no text that was in front for a moment between two sightings of the same app leaves no trace and would pass.
- The registration ID is not a secret. Any process of the same user that starts `recall mcp` with it is taken for that app. The step that turns this on must tie the recipient to something the caller cannot choose.
- Anything unclear is refused: two displays, an app change within 2 seconds, a frame with no linked moment, a frame whose pixels changed while the text did not.
- A request that picks an approval and then fails spends it, and the person has to approve again.
- Sharing depends on the decode and the JPEG encoder giving the same bytes twice. If they ever differ, the reply is "Unavailable".
- The whole encrypted video file is read into memory to decode a frame, up to 256 MB, once per request.
- The store that carries approvals from the app to `recall mcp`, and the window where a person previews and approves, are not built. That store must not be a file another process can write. Its `redeem` must work across processes as one step that consumes the whole batch or nothing, and must itself refuse anything revoked, expired or approved for another recipient.

Tests: `Tests/RecallServerTests/MCPVisualTests.swift` and `MCPVisualEvidenceTests.swift`, on synthetic recordings. The protocol tests go through `MCPServer.handle`. A few check the preview's reason or the encoder directly.
