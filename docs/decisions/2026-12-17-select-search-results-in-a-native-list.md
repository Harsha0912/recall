# Select search results in a native list

The search panel draws its results in an AppKit scroll view that reuses the SwiftUI row. A drag from one row to another marks a range, and the list scrolls when the pointer nears an edge or leaves the panel. Speed grows with how far past the edge the pointer is. Scrolling stops on mouse up, when the panel loses key status, and on Escape. A plain click still opens one moment.

We chose AppKit for the list because a drag has to keep its anchor while the list scrolls under a pointer that may be outside the panel. That needs the scroll position and the mouse events in one place. The SwiftUI scroll view gave us neither.

Marks are separate from the keyboard cursor. Shift-click extends from the anchor. When a drag or a modifier click ends, the cursor moves to the moving end of the range. Shift with an arrow key continues from that end, and still does if a new page of results reset the cursor. A plain arrow key ends the range, and the next Shift with an arrow starts a new one at the cursor and keeps the earlier marks. Command-click and Command-Return toggle one row. After Command removes rows, Shift extends from that row and marks it again, as other macOS lists do. Escape first cancels a drag, then clears the marks, then closes the panel.

Each mark holds the record's identity and the record as it was read. A row whose stored record later differs is dropped from the selection and counted in the bar. Rows appended by a later page never move a mark, the anchor or the moving end. A new search clears the selection.

Actions on a selection arrive as optional callbacks. The bar draws only the ones it was given. It never appears or disappears while the mouse is down, so the list does not resize under the pointer.

This costs us the SwiftUI list. Rows are laid out by hand at a fixed height, accessibility elements for rows are built by hand, and with results showing, Shift with Up or Down no longer selects text in the search field. VoiceOver cannot yet scroll to a row that is off screen.

See `SearchSelectionModel.swift` for the pointer and keyboard rules, `SearchResultsList.swift` for scrolling and accessibility, and `SearchDragTests.swift` and `SearchSelectionTests.swift` for the behaviour.
