# Keep the screen filter when a left-out window closes

Browsers open many small windows without an address, such as tooltips and address suggestions. Recall leaves each one out of the picture, which changes the ScreenCaptureKit filter. When the window closed, Recall changed the filter again, though there was nothing left to show. On a Mac where macOS takes seconds to change a filter, the next check has to wait for that.

Now Recall leaves the filter alone when the only difference is a left-out window that has closed. The filter keeps naming a window that no longer exists. The next change for another reason drops it.

A window counts as closed only when all of this is true:

- macOS returned a window list, and it isn't empty.
- The list includes windows that are hidden, minimized or on another Space, and this window isn't in it.
- Recall has seen which app owned the window, and that app is still in the list and still recorded.

Otherwise the filter changes as before.

If a window with the same number is listed again, Recall compares it with what the filter still leaves out. If it's allowed, the filter changes so it's shown. If it's left out, nothing changes, because it's already hidden. If the number now belongs to another app, pictures are refused until the filter has changed, because an exception for an app that isn't recorded would show the window instead of hiding it.

After a failed filter change, nothing is skipped until one has succeeded, because macOS may or may not have applied the failed one.

Known limits: Recall notices a number that belongs to another app only at its next check. Apple says a window's number is unique within a login session, so this shouldn't happen. This saves the change when a window closes, not the one that hides it. How many pictures it saves on a real Mac hasn't been measured.

With made-up windows on macOS 26.6, the stream and screenshots kept working for over three minutes after a window named in the filter had closed. macOS 27 hasn't been tested.
