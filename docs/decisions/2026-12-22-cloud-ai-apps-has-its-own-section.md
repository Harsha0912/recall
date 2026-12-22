# Give Remote MCP its own section, Cloud AI Apps

Remote MCP was a button inside AI Apps, and people didn't find it or know the name. It now has a section in the Settings sidebar, named in everyday words. "Remote MCP" is still on it and can be searched for.

The section is an ordinary page: one line on what it is for, the current state and one button. The button opens the Remote MCP page from `2026-12-21-remote-mcp-is-a-settings-page.md`, which is unchanged: address, pairing, consent steps, copy buttons, window and clean-up. The button in AI Apps on This Mac is gone, because those apps don’t run on this Mac.

The page does not open by itself when the section is selected. It takes keyboard focus and has a window of its own, and leaving it drops an address that was not paired yet. Arrow keys pass over every section, so that would happen by accident.

Selecting or finding the section only reads the state. It starts no check, opens no route and changes no pairing. A working link says **On**. A pause never hides a problem: if the route is broken, both are shown. A leftover Keychain item is mentioned after **Not set up**. Anything else is the page's own status text.

Leaving the Remote MCP page now returns to Cloud AI Apps. Neither is ever recorded as one of Recall's own windows.

See CloudAppsSectionTests, RemotePageTests and OwnWindowSceneTests.
