# Read a node's children in the same call as its role

The text walker and the browser address walk in `BrowserURLReader` asked each element for its role and subrole in one call, then for its list of children in a second call. `AXElementNode.readNode()` now asks for all three in one `AXUIElementCopyMultipleAttributeValues` call, and both walks use it. A group or window costs one call into the app instead of two, and a text element two instead of three. Each call costs Recall about 10 us of CPU, as measured in "2026-12-05: First CPU pass, measured offline" in `DECISIONS.md`.

This changes the order in "2026-11-28: Password fields are skipped by role and subrole, before any read". A password field's list of children now comes back in the same call as its role. The list holds references to elements and no text, and `readNode()` drops it when the role or subrole says `AXSecureTextField` or cannot be read. Neither walk ever asks a password field for its value or visits its children.

A children entry that comes back as an error counts as a failed read, as a single read does, so a browser walk marks the page uncertain. `kAXErrorNoValue`, `kAXErrorAttributeUnsupported` and a null entry mean no children. When the whole call fails, the node falls back to one read each for the role, the subrole and, unless it is a password field, the children.

The cost: the app also builds the children list for nodes whose children a walk skips. These are password fields, nodes a browser walk gives up on, such as one with no role or a field with no label, and each web area, whose children the text walk reads again together with its address and the address walk skips once it has the address. That is work in the other app but no extra call. When the whole call fails, each of these but a password field takes one extra read.

See `AXElementNode.swift`, `TextWalker.swift`, `BrowserURLReader.swift`, `RoleReadTests.swift`, `readsEachRoleAndItsChildrenInOneCallIntoTheApp` in `TextWalkerTests.swift` and `readsEachRoleOnceWhileWalkingInterfaceThenContent` in `BrowserURLReaderTests.swift`.
