# Count what Claude asked for today, not what it saw

`recall mcp` keeps a call receipt in `claude-status.json`: for the current day, the number of calls and the bytes of the reply for each tool. The menu shows it as one line under Connect to Claude…, for example "Claude asked 4 times today, about 1.2k tokens", and `recall status --claude` prints the split per tool.

## Why

People should be able to see that Claude got a little, not everything. Counts and bytes answer that without keeping any of the text Claude received.

## What we chose

- Only counts and bytes per tool name. No arguments, no reply text, no titles, so the file stays outside the encrypted database without breaking the rule that no plain text lands on disk.
- Tokens are estimated as bytes / 4. That is close enough for "about", and costs nothing.
- Each call re-reads the receipt from the file before adding to it. Claude Desktop and Claude Code each run their own `recall mcp`, and without the re-read each would overwrite the other's count. Two calls landing in the same instant can still lose one count, which is fine for a line that says "about".
- A new day starts a new receipt, so the file never grows.
- Recall.app reads the file only when the menu opens. No timer and no polling, so idle CPU does not change.
- The line is an info line next to Connect to Claude…, not a new menu action, and it is hidden until Claude asks something that day.

## Files

`Sources/RecallKit/ClaudeStatus.swift`, `Sources/RecallServer/MCP/MCPActivity.swift`, `Sources/RecallApp/StatusItemController.swift`. Tests: `Tests/RecallKitTests/CallReceiptTests.swift`, `Tests/RecallServerTests/MCPActivityTests.swift`, `Tests/RecallCLITests/ClaudeStatusLineTests.swift`, `Tests/RecallAppTests/MenuModelTests.swift`.
