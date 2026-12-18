# Share one part of a screen still only after an approval for that exact part

A screen still is at most 768 pixels on its longest side. On a 1920 by 1200 screen that shrinks everything to 40 percent, and small text stops being readable. This adds a way to ask for one part of one still at the screen's own resolution. It has no switch of its own. It comes with sharing screen images, which is off until you turn it on.

It builds on [Share a screen still over MCP only after an approval for that exact image](2026-12-17-screen-stills-need-an-approval-for-each-moment.md). Every rule there still holds.

## What you get today

Nothing changes until you turn on Screen Images for Paired Sessions in Settings. It is off by default. That one switch covers full stills and parts. With it on, a paired session can ask for a full still or for one part of one, and each request waits for your review. The text under the switch reads "When on, a paired AI app can ask for a screen or a close-up of part of one, which can show small text. You review each request before anything is sent." It then names the recording settings that new images need.

In the server, `VisualLimits.regions` is false by default. With it false, `get_screen_image` lists the same five parameters, and a call with `region` gets the same "Unknown parameter" error as any other unknown name. No request is opened. The app sets `regions` to true only for the gate it builds when that switch is on, and changes no other limit.

## The rule

A part of the screen is its own image. It needs its own preview and its own approval, and the full still is never sent in its place.

- The caller sends `region` with `at` and `display`: `left,top,width,height` in thousandths of the screen, from the top left, for example `350,400,400,300`. Whole numbers, width and height from 10 to 1000, all inside the screen. A region with an interval, with a fetch, or with no display is refused with a plain error. These rules do not depend on what was recorded, so the error reveals nothing.
- A region covers at most half the screen: width times height is at most 500,000 square thousandths. A larger one gets the same plain error. It is never shrunk, moved or cut to fit. To get a smaller part, the caller sends a new request, and that part gets its own preview and its own approval.
- One request is one part of one frame. The gate itself refuses a region without one exact time and one display. It counts toward the same 6 requests a minute and replaces an older request the same way.
- The part is cut in whole pixels of the recorded frame and rounded outward, so it covers what was asked and never leaves the frame. On a frame only a few pixels across, a part could round out to the whole frame. Such a part cannot be previewed, so that request ends as unavailable like any other refusal. A part is always less than the frame.
- The frame is decoded at its recorded size for this, not at the preview size. The decode is refused when the video track is rotated or its size is not the recorded size.
- The part goes through the same encoder and limits as a full still: longest side 768, at most 196,608 bytes, no metadata. A part of at most 768 screen pixels a side is sent unscaled unless its image is over the byte limit. A larger part is scaled down. The reply says whether the part was scaled. Nothing is scaled up.
- The request keeps its region. An approval is accepted only when it names that region and one of the frames offered for that request. So a full still cannot be approved for a region request, a part cannot be approved for a full request, and an approval cannot be moved to other coordinates or another frame after the preview. Two regions that cut the same pixels are still two regions.
- The approval also names the recorded frame size and the SHA-256 of the part's image bytes. Before sharing, the server cuts the part again and shares it only when the region, the frame size and the bytes all match.
- Every check on the full still runs for a part too, at the preview, before decoding and after it. A part skips none of them.
- The reply marks the image as a part: the asked region, its pixels in the frame, the frame size, whether it was scaled, and a line saying the rest of the frame was not shared.

## The approval window

A request for a part opens the same window as a full still, with two images side by side.

- "Will be shared" is the part, as the exact image bytes that would be sent.
- "Only on this Mac, not shared" is the whole still with the part outlined. It is never sent and cannot be approved.
- A line under them names the display, the part's pixels and the frame. It ends by saying that the position and the screen size go out with the part. An unscaled part reads "Part of Display 1, 768 × 360 px at 672, 480 of 1920 × 1200. This position and the screen size are sent with it." A scaled part also gets its sent size, as in "Part of Display 1, 960 × 600 px at 480, 300 of 1920 × 1200, sent scaled to 768 × 480 px. This position and the screen size are sent with it." The status line reads "1 part of a screen".
- The window opens only when both images come from the same frame, display and capture time, the part's region is the one asked, and its pixels match the cut. The app checks the region limits again by itself. If anything differs, no window opens and the request runs out unapproved.
- A part is the only image in its request. It cannot be mixed with full stills.
- "Approve once" cuts the part again. The approval goes through only when the new image has the same bytes, frame, display, capture time and cut as the one shown. It names the part, never the whole still.
- The Approve button is tied to what is on screen: the region, the cut and both images. If any of them changes, the earlier click approves nothing.

## What it costs

- A part at screen resolution shows small text that the full still blurs. The preview is the only protection for a secret in it, so the preview must show the part's exact pixels.
- The checks cover the whole frame, not the part. A frame that is refused for something outside the part stays refused.
- Decoding at the recorded size takes more memory than the preview size. Frames above 33,177,600 pixels are refused.
- One switch covers full stills and parts. Someone who turns it on for full stills also gets requests for parts. The text under the switch says a close-up can show small text, and the window shows each part before it is sent.
- Any other gate that sets `regions` to true needs a window that does the same four things: show the part's exact image, show where it sits in the full still, bind the region to the approval, and never show or approve the full still in its place.
- The half-screen limit is on the asked region, not on the cut. Rounding outward can add up to one pixel on each side, on any screen size, so the cut can be slightly more than half the pixels: about 50.3 percent at most on common screen sizes, and more only on a frame a few pixels across.
- The reply gives the recorded frame size in pixels, which the image alone does not show. The window shows the frame size and the part's position, and says both are sent.
- The window needs two previews of the same frame, the part and the whole still. If either fails, the request cannot be approved.
- The preview call can cut a part even while `regions` is false. The gate refuses to open or approve such a request, so nothing leaves the app.

## Where to look

`Sources/RecallServer/MCP/VisualRegion.swift` holds the region, the cut, the decode and the reply fields. The gate keeps the region in `VisualGate.swift`.

In `Sources/RecallApp`, `SettingsSection.swift` holds the switch and the text under it, `VisualSharingService.swift` sets the limit, `VisualShareCoordinator.swift` builds the two images, `VisualShareLink.swift` cuts the part again on approval, and `ShareApproval.swift` and `ShareApprovalPart.swift` hold the window's rules and layout.

Tests: `Tests/RecallServerTests/MCPVisualRegionTests.swift`, on generated recordings. One test records a 1920 by 1200 frame with a code drawn in strokes 2 pixels wide. A fixed reader gets the code from the approved part and fails to get it from the full still of the same frame. `MCPVisualRegionCoverageTests.swift` runs the same path against the real capture record. The window's tests are in `Tests/RecallAppTests`: `ShareApprovalTests.swift`, `VisualShareCoordinatorTests.swift`, `VisualSharingServiceTests.swift` and `ScreenImagesSetupHintTests.swift`.
