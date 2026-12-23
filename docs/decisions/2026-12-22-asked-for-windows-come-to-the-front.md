# Windows someone asked for come to the front

Since macOS 14, `NSApp.activate()` is a request that macOS can turn down while another app is
active. In a test on macOS 26.6.2, Settings opened from the menu, with the item chosen through
Accessibility, was on top and had the keyboard, but the other app stayed active. macOS then drew the
whole sidebar gray until the first click.

The same steps on the same Mac were repeated with two other calls. `NSRunningApplication.activate`
left the other app active too. `activate(ignoringOtherApps: true)` made Recall active every time, with
the sidebar in its normal colors.

`AskedWindow.show` uses `activate(ignoringOtherApps: true)`. It is for what directly follows a
person's choice: search and Settings, AI Apps, reopening Recall while the welcome
window is up, and the questions and answers behind a menu choice or shortcut.

What can appear later or by itself keeps the polite `NSApp.activate()`: the welcome window at launch,
the cleanup page after a failed quit, an AI app's request to share screen images, a local server that
failed to start or save its setting, the result of hiding an app when its history had to be checked
first, and the note about opening Recall from Applications.

Once Recall is really active, macOS keeps it active after its last window closes. So
`AskedWindow.asking` remembers which app was in front, and goes back to it when the question closes.
If the person looked at another app in between, it goes back to that one. It stays in Recall if they
asked from inside Recall, or if a Recall window opened meanwhile. The search panel already did this
for itself.

The result of Delete Recent comes a moment after the question. If the person is still in the app they
asked from, it comes to the front like the question did, and then gives that app back. If they moved
to another app, it keeps the polite call.

The meeting notes window still uses the polite call. It's being redesigned, and coming to the front
would need the same way back when it closes.
