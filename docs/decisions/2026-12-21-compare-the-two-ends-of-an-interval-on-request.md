# Compare the two ends of an interval, only on request

Someone who asks what changed on screen wants the screen before and the screen after. An interval request to `get_screen_image` already finds stored stills across a stretch of time, but it shares up to three. A client that can only take two had one other choice, two exact times, and an exact time returns nothing unless a still was stored in the five seconds before it. On a screen that changes rarely that is usually empty.

`get_screen_image` now takes `endpoints` together with `since` and `until`.

## What it does

- Left out, or `false`, a request behaves exactly as before: the same stills, the same bytes, the same reply.
- `true` shares only the first and the last of the stills the interval would have chosen from. They are the same stored frames, on one display, inside the same exact interval.
- With one eligible still, one is shared. It is never doubled, and the reply does not suggest that a second state existed.
- With none, the reply is the usual unavailable one.
- The choice is made before the preview. A person who reviews the request sees exactly those stills, approves once, and the request ID works once.
- The reply has the same fields as any interval reply. It does not say how many stills were left out, because a reply never says what else was recorded.

## What stays the same

Nothing about permission changes. A lock, a revoked grant, deleted records, hidden and excluded apps, the display rule, the call limit, the wait for approval, delivery and the settle step are the ones every interval request already goes through. The code path is the same. Only the list of candidate stills is shorter.

A client without image access still has no image tool and cannot use the field.

## What is refused

`endpoints` must be a JSON `true` or `false`. It needs both `since` and `until`. It is refused with `at`, with `region`, with `request`, and as any other type, also when it is `false`. The refusal is one fixed message and comes before anything is looked up, counted or shown for review.

## What two stills cannot show

- They do not show what happened between them. A change that came and went leaves both ends alike. In generated sessions with a 1.5 second flash on a busy screen, the two ends showed the flash in fewer than one session in ten. The usual interval, with its middle still, is the better request for that, and it stays the default.
- They do not show what was clicked, or why the screen changed.
- They show one display. They say nothing about an app on another display.
- Two stills that look alike are not proof that nothing changed.

The field's description in the tool list says the first of these in one sentence, so a client reads it where it decides what to ask.

## Why a field and not something else

Without a field, two stills can only be asked for as two exact times. In generated sessions with a lasting change and rare screen changes, two exact times showed both states in about a quarter of sessions and the two ends of an interval in about half. The usual interval finds as much, but can share three stills where the two ends share two.

## A client may ask to approve the tool again

The tool list now shows one more optional field and one more sentence in the description. Every earlier field is unchanged. A client that pins tool definitions, or asks its user to approve a tool when its definition changes, may refresh or ask again after updating Recall.

## Where to look

`Sources/RecallServer/MCP/VisualEndpoints.swift` holds the parsing, the selection and the field's description. `VisualTool.swift` lists the field and calls the two functions. `Tests/RecallServerTests/VisualEndpointsTests.swift` runs each case through the server on generated recordings, in a reviewed session, a full access session and a remote session.
