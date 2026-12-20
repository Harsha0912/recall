# Choose the middle screen still by capture time

This clarifies how [screen stills](2026-12-17-screen-stills-need-an-approval-for-each-moment.md) sample an interval. With more than three eligible frames on one display, keep the first and last. Pick the interior frame closest to halfway between those two captures. An equal distance favors the earlier frame.

For example, with eligible frames at seconds 0, 1, 2 and 4, counting frames picked 0, 1 and 4. Picking 0, 2 and 4 reduces the longest gap from three seconds to two. A brief change at second 2 now reaches the preview. A change confined to second 1 can still be missed. The returned timestamps describe only the sampled images.

The selector in `Sources/RecallServer/RecallQueries+Visual.swift` makes one pass over the interior timestamps. It reads no additional frames and keeps the same request bounds and image limit. `Tests/RecallServerTests/MCPVisualIntervalTests.swift` checks the decoded positions of a moving square against the timestamps and approval candidates, including when the middle frame falls outside the request or lacks a capture witness.
