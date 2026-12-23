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
asked from, or Recall itself is in front, it comes to the front like the question did. Then it gives
back the app they asked from, unless a Recall window opened meanwhile. If they moved to another app,
it keeps the polite call, and gives that app back.

A deletion that failed, may have left something behind or still has to scrub the database file
always keeps the polite call. The person may already be typing in their app again, and a Return
meant for that app could close the message before they read it. The same goes for the question to
try again, where Return means no and Recall forgets the chosen time. macOS can still grant the
polite call, so this lowers that chance and doesn't rule it out. Closing any of them gives back the
app in front when it opened. A queued removal of copies on Google Drive counts as clean, because it
follows by itself.

If Recall's history can't be reached after Try Again, or the Mac is locked by then, the message stays
as it was before: polite, with nothing given back.

The meeting notes window still uses the polite call. It's being redesigned, and coming to the front
would need the same way back when it closes.
