# Make Remote MCP a page in Settings

Remote MCP was a separate window. Opening it took focus from Settings, so Settings closed behind it. It is now a page under AI Apps in the same panel. Settings and the menu open the same page. **Back to AI Apps**, Escape and Command-W leave the page and keep Settings open.

The page is only a view of RemoteAccess. Leaving it, closing Settings or reopening it never stops a link, changes a pairing or touches Keychain. As before, leaving retires an address that has not been paired yet.

**What the window did that the page has to keep**

- You set up a client in another app while this is open. Quick Search closes when you click elsewhere, so the panel stays open while this page is showing.
- Capture tools that list ordinary windows must still find it (#819). While the page is showing, the panel is a normal-level window named Remote MCP and allows read-only sharing. It has a window of its own: opening or leaving the page replaces the window in the same place. So if you share the Remote MCP window in a call, the share ends when you leave. It can never turn into Settings or your history.
- After a failed quit it shows cleanup only, without the sidebar or Back, as the window did.
- Command-C copies the address on this page only. Locking or sleeping closes the panel and clears a copied authorization value.

Pausing used to hide the window. The page stays and says access is paused, with no address or copy buttons.

The second half of a double-click that opened or left the page is dropped. When the page opens, or its buttons change, clicks wait one double-click interval, so a late click cannot press a button that just appeared. That includes the copy buttons that appear when a paired route becomes ready. The wait covers the pointer only, not the keyboard or VoiceOver. A route going up or down does not hold back **Stop and Revoke**.

The warnings come first, so they are in view beside **Start Personal Funnel**. A panel someone made smaller grows back to its usual size on this page, and cannot be made smaller than that until they leave it. It keeps that size after they leave. The image choices and their warning stay beside **Start Personal Funnel**, outside the part that scrolls. The full-image choice is always shown and stays off until images are included, so turning on images never moves another choice under the pointer. The line that says Stop and Revoke disconnects every client stays beside that button.

After a failed quit the page opens even if Recall still thinks the Mac is locked, because Recall has stopped listening for unlocks by then. It shows no address or history.

**What changed for an address you have not paired yet**

The Search and Replay shortcuts use the same panel, so they leave the page and retire that address. So do reopening Recall from Finder, the other menu items that open Settings, deleting recent history, and choosing Settings… while the page is in front. Nothing is live yet, and **Check Tailscale** gets a new address. Choosing Settings… while the page is behind another window brings the page back with its address.

Opening the page takes keyboard focus off the Settings sidebar, so an arrow key cannot leave the page by accident. Going back does not return it. Click the sidebar or press Tab to use the arrow keys there again.

See RemotePageTests, RemoteAccessTests and RemoteSetupTests.
