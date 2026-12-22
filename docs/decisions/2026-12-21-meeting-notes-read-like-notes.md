# Meeting notes read like notes

The meeting notes window showed full UTC timestamps on every line, and small notes and transcript areas that were hard to read.

The window now opens at 760 by 720 points, or shorter on a small display, and scrolls when it is too short to show everything. The title, notes and transcript share its height. Times use the Mac's clock, such as 3:01:16 PM. The date and time range appear once at the top. A microphone or speaker symbol shows where each line came from, with its name in a tooltip and for VoiceOver.

**Copied notes change too.** Copy Notes adds the app, date and time range under the title, and its quotes use the same short times. They no longer carry a time zone or fractions of a second, so two quotes can show the same time if the clocks go back during a call or it runs past a day. Copy Meeting Context is unchanged.

The warning about losing notes is always shown beside the copy buttons and names locking, sleep, changing hidden apps, deleting history and updating. `recall quit`, logging out and shutting down also clear the notes without asking, as [Ask before closing edited meeting notes](2026-12-21-ask-before-closing-edited-meeting-notes.md) explains. The line about unconfirmed invitees stays after Calendar suggestions fill the fields.

See MeetingNotesCloseTests and MeetingHighlightsTests.
